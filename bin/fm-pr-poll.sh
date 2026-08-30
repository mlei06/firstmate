#!/usr/bin/env bash
# Static watcher program for a validated PR/MR poll sidecar.
# It emits exactly one merged line for a merged PR or MR and stays silent
# otherwise, including on every error, so a failed lookup can never be read as
# a merge. The provider-tagged identity is data in the sidecar and is never
# interpolated into this source: these bytes are identical for every task.
# Each provider is read through its own standard CLI, gh for GitHub, glab for
# GitLab and az for Azure DevOps, so an upstream checkout needs no extra
# tooling to follow any of them.
set -u
LC_ALL=C
export LC_ALL

if [ "$#" -eq 6 ] && [ "$1" = --validated ]; then
  provider=$2
  url=$3
  host=$4
  path=$5
  number=$6
elif [ "$#" -eq 0 ]; then
  case "$0" in
    *.check.sh) data=${0%.check.sh}.pr-poll ;;
    *) exit 0 ;;
  esac

  [ -f "$data" ] && [ ! -L "$data" ] || exit 0
  { exec 3< "$data"; } 2>/dev/null || exit 0
  IFS= read -r provider <&3 || exit 0
  IFS= read -r url <&3 || exit 0
  IFS= read -r host <&3 || exit 0
  IFS= read -r path <&3 || exit 0
  IFS= read -r number <&3 || exit 0
  if IFS= read -r _extra <&3; then
    exit 0
  fi
  exec 3<&-
else
  exit 0
fi

case "$number" in
  [1-9]*) ;;
  *) exit 0 ;;
esac
case "$number" in
  *[!0-9]*) exit 0 ;;
esac

# Every component is revalidated here rather than trusted from the sidecar, and
# the stored URL must then be exactly reconstructible from those components, so
# a doctored sidecar cannot redirect this poll at another host or project.
case "$provider" in
  github)
    [ "$host" = github.com ] || exit 0
    owner=${path%%/*}
    repo=${path#*/}
    [ "${#owner}" -ge 1 ] && [ "${#owner}" -le 39 ] || exit 0
    case "$owner" in
      *[!A-Za-z0-9-]*|-*|*-|*--*) exit 0 ;;
    esac
    [ "${#repo}" -ge 1 ] && [ "${#repo}" -le 100 ] || exit 0
    case "$repo" in
      .|..|*[!A-Za-z0-9._-]*) exit 0 ;;
    esac
    [ "$url" = "https://github.com/$owner/$repo/pull/$number" ] || exit 0
    state=$(gh pr view "$url" --json state -q .state 2>/dev/null) || exit 0
    [ "$state" = MERGED ] && printf '%s\n' merged
    ;;
  gitlab)
    [ "${#host}" -ge 1 ] && [ "${#host}" -le 253 ] || exit 0
    [ "$host" != github.com ] || exit 0
    case "$host" in
      .*|*.|*..*|*[!a-z0-9.-]*) exit 0 ;;
    esac
    [ "${#path}" -ge 3 ] && [ "${#path}" -le 1024 ] || exit 0
    case "$path" in
      /*|*/|*//*) exit 0 ;;
    esac
    # A GitLab project sits under at least one group at no fixed depth, and
    # GitLab reserves the "-" segment as its route separator.
    rest=$path
    segments=0
    while [ -n "$rest" ]; do
      case "$rest" in
        */*) segment=${rest%%/*}; rest=${rest#*/} ;;
        *) segment=$rest; rest= ;;
      esac
      segments=$((segments + 1))
      [ "$segments" -le 20 ] || exit 0
      [ "${#segment}" -ge 1 ] && [ "${#segment}" -le 255 ] || exit 0
      case "$segment" in
        .|..|-*|*.git|*.atom|*[!A-Za-z0-9._-]*) exit 0 ;;
      esac
    done
    [ "$segments" -ge 2 ] || exit 0
    [ "$url" = "https://$host/$path/-/merge_requests/$number" ] || exit 0
    # glab resolves the instance from the project URL passed to -R, so the host
    # comes from the validated record rather than glab's configured default.
    # It cannot take a merge request URL the way gh does: that form shells out
    # to git for the current repository, and the watcher runs in no repository.
    # The state is read from glab's own field output rather than its JSON,
    # because plain glab has no field selector and firstmate does not require a
    # JSON processor; only an exact "merged" wakes, so a changed format or an
    # unreadable merge request stays silent instead of reporting a merge.
    raw=$(glab mr view "$number" -R "https://$host/$path" 2>/dev/null) || exit 0
    state=$(printf '%s\n' "$raw" | sed -n 's/^state:[[:space:]]*//p' | head -1) || exit 0
    [ "$state" = merged ] && printf '%s\n' merged
    ;;
  azure)
    [ "${#host}" -ge 1 ] && [ "${#host}" -le 253 ] || exit 0
    [ "$host" != github.com ] || exit 0
    case "$host" in
      .*|*.|*..*|*[!a-z0-9.-]*) exit 0 ;;
    esac
    [ "${#path}" -ge 6 ] && [ "${#path}" -le 1024 ] || exit 0
    case "$path" in
      /*|*/|*//*) exit 0 ;;
    esac
    # Azure DevOps reserves "_git" between the project and the repository and
    # always places it second to last. Depth is not fixed, because the
    # organization may live in the host and the project may be omitted, so the
    # reserved segment's position is validated rather than the segment count.
    rest=$path
    segments=0
    gitpos=0
    while [ -n "$rest" ]; do
      case "$rest" in
        */*) segment=${rest%%/*}; rest=${rest#*/} ;;
        *) segment=$rest; rest= ;;
      esac
      segments=$((segments + 1))
      [ "$segments" -le 20 ] || exit 0
      [ "${#segment}" -ge 1 ] && [ "${#segment}" -le 255 ] || exit 0
      case "$segment" in
        .|..) exit 0 ;;
      esac
      if [ "$segment" = _git ]; then
        [ "$gitpos" -eq 0 ] || exit 0
        gitpos=$segments
      else
        # A percent escape is accepted only in its exact three-character form
        # with uppercase hexadecimal digits, so one pull request keeps one
        # canonical spelling that reconstructs byte for byte.
        chars=$segment
        while [ -n "$chars" ]; do
          case "$chars" in
            %[0-9A-F][0-9A-F]*) chars=${chars#???} ;;
            %*) exit 0 ;;
            [A-Za-z0-9._~-]*) chars=${chars#?} ;;
            *) exit 0 ;;
          esac
        done
      fi
    done
    [ "$segments" -ge 2 ] || exit 0
    [ "$gitpos" -eq $((segments - 1)) ] || exit 0
    # A visualstudio.com host carries the organization itself. Every other Azure
    # form addresses the repository through an organization or collection in the
    # first segment, so a path opening with the reserved segment names none.
    case "$host" in
      *.visualstudio.com) org="https://$host" ;;
      *)
        [ "$gitpos" -ge 2 ] || exit 0
        org="https://$host/${path%%/*}"
        ;;
    esac
    [ "$url" = "https://$host/$path/pullrequest/$number" ] || exit 0
    # az resolves the instance from --org, so the organization comes from the
    # validated record rather than any configured default, and a pull request id
    # is organization scoped so no project is needed. az has a built-in field
    # selector, so unlike the GitLab path this needs no JSON processor.
    # Azure reports a merged pull request as "completed"; only that exact value
    # wakes firstmate, so "abandoned", "active", an unreadable pull request, a
    # missing extension, or a missing CLI stays silent rather than reporting a
    # merge that did not happen.
    status=$(az repos pr show --id "$number" --org "$org" --query status -o tsv 2>/dev/null) || exit 0
    [ "$status" = completed ] && printf '%s\n' merged
    ;;
  *) exit 0 ;;
esac
exit 0
