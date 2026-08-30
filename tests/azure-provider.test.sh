#!/usr/bin/env bash
# Azure DevOps provider: identity parsing, organization derivation, and the
# merge poll. Every az call is served by a stub on PATH, so no network or
# credential is touched.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-pr-lib.sh"

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }

# accept <url> <provider> <host> <path> <number>
accept() {
  local url=$1 provider=$2 host=$3 path=$4 number=$5
  if ! fm_pr_url_parse "$url"; then
    bad "should parse: $url"
    return
  fi
  if [ "$FM_PR_PROVIDER" = "$provider" ] && [ "$FM_PR_HOST" = "$host" ] \
    && [ "$FM_PR_PATH" = "$path" ] && [ "$FM_PR_NUMBER" = "$number" ]; then
    ok
  else
    bad "wrong identity for $url: got $FM_PR_PROVIDER/$FM_PR_HOST/$FM_PR_PATH/$FM_PR_NUMBER"
  fi
}

reject() {
  local url=$1 why=$2
  if fm_pr_url_parse "$url"; then
    bad "should refuse ($why): $url -> $FM_PR_PROVIDER/$FM_PR_HOST/$FM_PR_PATH"
  else
    ok
  fi
}

echo "-- existing providers still parse"
accept "https://github.com/kunchenguid/firstmate/pull/750" \
  github github.com "kunchenguid/firstmate" 750
accept "https://gitlab.com/KarotKris/gitlab-merge-watch-fixture/-/merge_requests/1" \
  gitlab gitlab.com "KarotKris/gitlab-merge-watch-fixture" 1
accept "https://gitlab.example/group/subgroup/project/-/merge_requests/7" \
  gitlab gitlab.example "group/subgroup/project" 7

echo "-- azure: the three url forms"
accept "https://dev.azure.com/chintand/DataLogger/_git/DataLogger/pullrequest/12" \
  azure dev.azure.com "chintand/DataLogger/_git/DataLogger" 12
accept "https://chintand.visualstudio.com/DataLogger/_git/DataLogger/pullrequest/12" \
  azure chintand.visualstudio.com "DataLogger/_git/DataLogger" 12
accept "https://tfs.example.internal/DefaultCollection/Proj/_git/repo/pullrequest/3" \
  azure tfs.example.internal "DefaultCollection/Proj/_git/repo" 3

echo "-- azure: project omitted when it shares the repository name"
accept "https://dev.azure.com/chintand/_git/DataLogger/pullrequest/4" \
  azure dev.azure.com "chintand/_git/DataLogger" 4
accept "https://chintand.visualstudio.com/_git/DataLogger/pullrequest/4" \
  azure chintand.visualstudio.com "_git/DataLogger" 4

echo "-- azure: percent-encoded project name"
accept "https://dev.azure.com/chintand/My%20Project/_git/repo/pullrequest/9" \
  azure dev.azure.com "chintand/My%20Project/_git/repo" 9

# Real repository name from a live organization: Azure percent-encodes both the
# space and the parentheses, in uppercase hexadecimal, which is what the escape
# rule above is built for.
accept "https://chintand.visualstudio.com/DataLogger/_git/DataLogger_Analyzer%20%28Deprecated%29/pullrequest/5"   azure chintand.visualstudio.com "DataLogger/_git/DataLogger_Analyzer%20%28Deprecated%29" 5

echo "-- azure: refusals"
reject "https://dev.azure.com/chintand/DataLogger/pullrequest/12" "no _git segment"
reject "https://dev.azure.com/_git/DataLogger/pullrequest/4" "no organization before _git"
reject "https://dev.azure.com/chintand/_git/proj/_git/repo/pullrequest/1" "second _git"
reject "https://dev.azure.com/chintand/_git/DataLogger/pullrequest/0" "zero id"
reject "https://dev.azure.com/chintand/_git/DataLogger/pullrequest/01" "leading zero id"
reject "https://dev.azure.com/chintand/_git/DataLogger/pullrequest/x" "non numeric id"
reject "http://dev.azure.com/chintand/_git/DataLogger/pullrequest/1" "not https"
reject "https://github.com/o/r/_git/repo/pullrequest/1" "github.com host"
reject "https://dev.azure.com/chintand/My%2GProject/_git/repo/pullrequest/9" "bad escape"
reject "https://dev.azure.com/chintand/My%20project/_git/repo/pullrequest/9x" "trailing junk"
reject "https://dev.azure.com/chintand/../_git/repo/pullrequest/1" "dot dot segment"
reject "https://DEV.AZURE.COM/chintand/_git/repo/pullrequest/1" "uppercase host"

echo "-- azure: organization derivation"
org_is() {
  local host=$1 path=$2 want=$3 got
  got=$(fm_pr_azure_org_url "$host" "$path")
  if [ "$got" = "$want" ]; then
    ok
  else
    bad "org for $host/$path: got $got want $want"
  fi
}
org_is dev.azure.com "chintand/DataLogger/_git/DataLogger" "https://dev.azure.com/chintand"
org_is dev.azure.com "chintand/_git/DataLogger" "https://dev.azure.com/chintand"
org_is chintand.visualstudio.com "DataLogger/_git/DataLogger" "https://chintand.visualstudio.com"
org_is chintand.visualstudio.com "_git/DataLogger" "https://chintand.visualstudio.com"
org_is tfs.example.internal "DefaultCollection/Proj/_git/repo" "https://tfs.example.internal/DefaultCollection"

echo "-- azure: the merge poll"
STUB=$(mktemp -d)
trap 'rm -rf -- "$STUB"' EXIT
mkdir -p "$STUB/bin"
make_az() {  # <status-to-report> [expected-org]
  cat > "$STUB/bin/az" <<STUBEOF
#!/usr/bin/env bash
# Records its arguments so the test can assert what the poll addressed.
printf '%s\n' "\$*" >> "$STUB/az.args"
printf '%s\n' "$1"
STUBEOF
  chmod 0755 "$STUB/bin/az"
  : > "$STUB/az.args"
}

poll() {  # <provider> <url> <host> <path> <number>
  PATH="$STUB/bin:$PATH" "$ROOT/bin/fm-pr-poll.sh" --validated "$@" 2>/dev/null
}

AZ_URL="https://dev.azure.com/chintand/DataLogger/_git/DataLogger/pullrequest/12"
AZ_PATH="chintand/DataLogger/_git/DataLogger"

make_az completed
out=$(poll azure "$AZ_URL" dev.azure.com "$AZ_PATH" 12)
if [ "$out" = merged ]; then
  ok
else
  bad "completed should wake, got '$out'"
fi
if grep -q -- "--org https://dev.azure.com/chintand" "$STUB/az.args"; then
  ok
else
  bad "poll addressed the wrong organization: $(cat "$STUB/az.args")"
fi
if grep -q -- "--id 12" "$STUB/az.args"; then
  ok
else
  bad "poll used the wrong id"
fi

make_az active
out=$(poll azure "$AZ_URL" dev.azure.com "$AZ_PATH" 12)
if [ -z "$out" ]; then
  ok
else
  bad "active must stay silent, got '$out'"
fi

make_az abandoned
out=$(poll azure "$AZ_URL" dev.azure.com "$AZ_PATH" 12)
if [ -z "$out" ]; then
  ok
else
  bad "abandoned must stay silent, got '$out'"
fi

make_az completed
out=$(poll azure "https://dev.azure.com/evil/DataLogger/_git/DataLogger/pullrequest/12" \
  dev.azure.com "$AZ_PATH" 12)
if [ -z "$out" ]; then
  ok
else
  bad "a doctored url must not reconstruct, got '$out'"
fi

out=$(poll azure "$AZ_URL" dev.azure.com "chintand/DataLogger/DataLogger" 12)
if [ -z "$out" ]; then
  ok
else
  bad "a path with no _git must be refused, got '$out'"
fi

VS_URL="https://chintand.visualstudio.com/DataLogger/_git/DataLogger/pullrequest/12"
make_az completed
out=$(poll azure "$VS_URL" chintand.visualstudio.com "DataLogger/_git/DataLogger" 12)
if [ "$out" = merged ]; then
  ok
else
  bad "visualstudio.com form should wake, got '$out'"
fi
if grep -q -- "--org https://chintand.visualstudio.com " "$STUB/az.args"; then
  ok
else
  bad "visualstudio org wrong: $(cat "$STUB/az.args")"
fi

echo "-- azure: a missing az stays silent rather than reporting a merge"
out=$(PATH="$STUB/empty:/usr/bin:/bin" "$ROOT/bin/fm-pr-poll.sh" --validated \
  azure "$AZ_URL" dev.azure.com "$AZ_PATH" 12 2>/dev/null)
if [ -z "$out" ]; then
  ok
else
  bad "missing az must stay silent, got '$out'"
fi

echo "-- host literals in executable code"
# GitLab's rule is total absence of its host, because a GitLab host is pure
# identity. Azure cannot inherit that rule unchanged: the organization lives in
# the FIRST PATH SEGMENT on the shared cloud host and on self-hosted Server, but
# in the HOST ITSELF on a legacy per-organization host, and the two produce
# identical path shapes. No path shape can disambiguate them, so the legacy host
# suffix is load bearing. It is asserted precisely here rather than banned.
code_of() { sed 's/[[:space:]]*#.*$//' "$1"; }

for f in bin/fm-pr-lib.sh bin/fm-pr-poll.sh; do
  if code_of "$ROOT/$f" | grep -q "dev\.azure\.com"; then
    bad "$f references the shared cloud host in executable code"
  else
    ok
  fi
done

for f in bin/fm-pr-lib.sh bin/fm-pr-poll.sh; do
  stray=$(code_of "$ROOT/$f" | grep "visualstudio\.com" | grep -vc '\*\.visualstudio\.com)')
  if [ "$stray" -eq 0 ]; then
    ok
  else
    bad "$f uses the legacy host outside the organization-position discriminator"
  fi
done

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
