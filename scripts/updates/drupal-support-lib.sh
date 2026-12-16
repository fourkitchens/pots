#!/bin/bash
#
# Shared helpers for asking drupal.org which release branches are still supported.
#
# Sourced by run-update and select-packages-composer. Override it at
# ./.circleci/scripts/updates/drupal-support-lib.sh to change where support data comes from.
#
# drupal.org's release-history feed lists a project's supported branches, e.g. for core:
#
#   https://updates.drupal.org/release-history/drupal/current
#   <supported_branches>10.6.,11.4.,11.5.,12.0.</supported_branches>
#
# A version outside every listed branch is on a dead branch: it will receive no further
# releases, security ones included.
#
# Inputs:
#   UPDATE_DRUPAL_ORG_TIMEOUT  seconds to wait on the feed. Default 15.
#   UPDATE_STATE_DIR           where fetched feeds are cached for the rest of the run.
#
# Every failure to reach drupal.org answers "supported": the conservative reading, which
# leaves the caller on its normal path.

# Fetch (once per run) and print a project's release-history feed; empty on failure.
drupal_release_feed() {
  local project="$1" cache=""
  if [ -n "${UPDATE_STATE_DIR:-}" ]; then
    mkdir -p "$UPDATE_STATE_DIR/drupal-feeds" 2>/dev/null || true
    cache="$UPDATE_STATE_DIR/drupal-feeds/${project}.xml"
    if [ -s "$cache" ]; then
      cat "$cache"
      return 0
    fi
  fi
  local feed
  feed="$( curl -sS --max-time "${UPDATE_DRUPAL_ORG_TIMEOUT:-15}" \
    "https://updates.drupal.org/release-history/${project}/current" 2>/dev/null || true )"
  # Only a real project document is cached: an <error> answer may be transient.
  if [ -n "$cache" ] && printf '%s' "$feed" | grep -q '<project'; then
    printf '%s' "$feed" > "$cache" 2>/dev/null || true
  fi
  printf '%s' "$feed"
}

# Print a project's supported branches as published ("10.6.,11.4.,..."); empty when the
# feed could not be fetched or does not declare any.
drupal_supported_branches() {
  drupal_release_feed "$1" \
    | tr -d '\n' \
    | sed -n 's|.*<supported_branches>\([^<]*\)</supported_branches>.*|\1|p'
}

# Succeeds when a drupal/* contrib package's installed version is on a branch drupal.org no
# longer supports, or the project itself is marked unsupported/unpublished. Not for core:
# its feed is "drupal", not "core"; use drupal_supported_branches drupal + core_minor_target.
drupal_branch_unsupported() {
  # $1 = composer package name, $2 = installed version
  local pkg="$1" version="$2" project feed supported branch
  case "$pkg" in
    drupal/*) project="${pkg#drupal/}" ;;
    *) return 1 ;;
  esac
  feed="$( drupal_release_feed "$project" )"
  [ -z "$feed" ] && return 1
  # An explicitly unsupported or unpublished project counts on its own.
  if printf '%s' "$feed" | grep -qE '<project_status>(unsupported|unpublished)</project_status>'; then
    return 0
  fi
  supported="$( printf '%s' "$feed" \
    | tr -d '\n' \
    | sed -n 's|.*<supported_branches>\([^<]*\)</supported_branches>.*|\1|p' )"
  # No supported_branches element means the project does not declare them; do not guess.
  [ -z "$supported" ] && return 1
  # Drupal strips the "8.x-" prefix from semver-style contrib versions in composer.
  version="${version#v}"
  local branches
  IFS=',' read -r -a branches <<< "$supported"
  for branch in "${branches[@]}"; do
    branch="${branch#8.x-}"
    [ -z "$branch" ] && continue
    case "$version" in
      "$branch"*) return 1 ;;
    esac
  done
  return 0
}

# The core minor a site on an unsupported minor should move to. Pure: no network.
#
#   $1  installed core version, e.g. 11.3.23
#   $2  supported branches as drupal.org publishes them, e.g. "10.6.,11.4.,11.5.,12.0."
#
# Prints "MAJOR.MINOR" of the LOWEST supported branch in the same major with a higher minor
# -- the smallest move that lands on a supported minor. Prints nothing when the installed
# minor is supported, when nothing in its major is (a major is never crossed), or when the
# input cannot be read.
core_minor_target() {
  local version="${1#v}" branches="$2"
  local major minor branch b_major b_minor best=""
  [[ "$version" =~ ^([0-9]+)\.([0-9]+)(\.|$) ]] || return 0
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  [ -z "$branches" ] && return 0
  local list
  IFS=',' read -r -a list <<< "$branches"
  for branch in "${list[@]}"; do
    branch="${branch%.}"
    [[ "$branch" =~ ^([0-9]+)\.([0-9]+)$ ]] || continue
    b_major="${BASH_REMATCH[1]}"
    b_minor="${BASH_REMATCH[2]}"
    [ "$b_major" -eq "$major" ] || continue
    # The installed minor is supported: nothing to move.
    [ "$b_minor" -eq "$minor" ] && return 0
    if [ "$b_minor" -gt "$minor" ]; then
      if [ -z "$best" ] || [ "$b_minor" -lt "$best" ]; then
        best="$b_minor"
      fi
    fi
  done
  [ -n "$best" ] && printf '%s.%s\n' "$major" "$best"
  return 0
}
