#!/usr/bin/env bash
# Hermetic tests of bundle.mjs (the bundle intake) and of artifact-extract's bundle refusals.
# Needs node and jq only: no browser, no network.
set -uo pipefail
# This suite needs node (the harness image has none): run it through `make artifact-port-browser`.
# A missing node is a failure, never a silent skip.
command -v node >/dev/null 2>&1 || { echo "bundle.test: node is required and was not found; did not run (make artifact-port-browser)" >&2; exit 1; }
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DRV="$DIR/fixtures/bundle-driver.mjs"
CHECK="$DIR/bundle.mjs"
TMP=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1" >&2; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$name"; fi; }
drv() { node "$DRV" "$@" 2>&1; }
# refuses <name> <dir> <message fragment>: the intake throws a BundleError naming it.
refuses() {
  local out rc=0; out=$(drv read "$2") || rc=$?
  if [ "$rc" = 2 ] && grep -qF -- "$3" <<<"$out"; then ok; else bad "$1: rc=$rc out=${out:0:200}"; fi
}
# allows <name> <dir>: (must remain allowed)
allows() {
  local out rc=0; out=$(drv read "$2") || rc=$?
  if [ "$rc" = 0 ]; then ok; else bad "$1: rc=$rc out=${out:0:200}"; fi
}
# mk <dir> <entry> <file>...: a bundle of already-created files
mk() {
  local d=$1 entry=$2; shift 2
  printf '%s\n' "$@" | jq -R . | jq -s --arg e "$entry" '{entry:$e,files:.}' >"$d/bundle.json"
}
fresh() { rm -rf "$TMP/b"; mkdir -p "$TMP/b"; }
put() { mkdir -p "$(dirname "$TMP/b/$1")"; printf '%s' "${2:-x}" >"$TMP/b/$1"; }

# --- allowed cases, URL keys
fresh; put index.html '<p>hi</p>'; put "a b.html" b; put sub/deep/app.mjs 'export {}'; put 'p%q.css' c; put 'what?.txt' d
mk "$TMP/b" index.html index.html "a b.html" sub/deep/app.mjs 'p%q.css' 'what?.txt'
OUT=$(drv read "$TMP/b")
check "a listed subdirectory file, a space, a .mjs and a % name are allowed" test -n "$OUT"
check "origin is the virtual origin" jq -e '.origin == "https://artifact.invalid"' <<<"$OUT"
check "entry key" jq -e '.entryKey == "/index.html"' <<<"$OUT"
check "a space is %20" jq -e '.keys | index("/a%20b.html")' <<<"$OUT"
check "a literal % is %25" jq -e '.keys | index("/p%25q.css")' <<<"$OUT"
check "a ? is %3F" jq -e '.keys | index("/what%3F.txt")' <<<"$OUT"
check "a subdirectory file keeps its slashes" jq -e '.keys | index("/sub/deep/app.mjs")' <<<"$OUT"
check ".mjs is text/javascript" jq -e '.types["/sub/deep/app.mjs"] == "text/javascript"' <<<"$OUT"
check "html type" jq -e '.types["/index.html"] == "text/html; charset=utf-8"' <<<"$OUT"
check "unknown extension is octet-stream" bash -c 'printf x >"$0/b/z.bin"; jq ".files += [\"z.bin\"]" "$0/b/bundle.json" >"$0/bj" && mv "$0/bj" "$0/b/bundle.json"; node "$1" read "$0/b" | jq -e ".types[\"/z.bin\"] == \"application/octet-stream\""' "$TMP" "$DRV"
check "bodies are the file bytes" jq -e '.bodies["/index.html"] == "<p>hi</p>"' <<<"$OUT"

# the URL-looking names: files whose names look like encoded dot segments are encoded, not decoded
fresh; put index.html; put '%2e%2e' a; put '%252e%252e' b; put '%20' c; put '%2520' d; put '%2f' e
mk "$TMP/b" index.html index.html '%2e%2e' '%252e%252e' '%20' '%2520' '%2f'
OUT=$(drv read "$TMP/b")
check "%2e%2e is a plain name, key /%252e%252e" jq -e '.keys | index("/%252e%252e")' <<<"$OUT"
check "%252e%252e is key /%25252e%25252e" jq -e '.keys | index("/%25252e%25252e")' <<<"$OUT"
check "%20 is key /%2520" jq -e '.keys | index("/%2520")' <<<"$OUT"
check "%2520 is key /%252520" jq -e '.keys | index("/%252520")' <<<"$OUT"
check "%2f is key /%252f" jq -e '.keys | index("/%252f")' <<<"$OUT"
check "no key is a dot segment after URL normalisation" jq -e '.keys | all(. as $k | ("https://artifact.invalid" + $k) | test("/\\.\\.?(/|$)") | not)' <<<"$OUT"
fresh; put index.html; mk "$TMP/b" index.html index.html index.html
refuses "the same path listed twice is a duplicate key" "$TMP/b" "share the key"
fresh; put index.html; put a.txt; mk "$TMP/b" index.html index.html a.txt "a.txt"
refuses "duplicate listed path refused" "$TMP/b" "share the key"

# --- refusals
fresh; put index.html; ln -s index.html "$TMP/b/link.html"; mk "$TMP/b" index.html index.html link.html
refuses "a symlink" "$TMP/b" "symlink"
fresh; put index.html; mkdir "$TMP/b/real"; put real/x.js; ln -s real "$TMP/b/via"; mk "$TMP/b" index.html index.html via/x.js
refuses "a symlinked directory in the path" "$TMP/b" "symlink"
fresh; put index.html; mkfifo "$TMP/b/pipe.txt"; mk "$TMP/b" index.html index.html pipe.txt
refuses "a FIFO (and the intake does not hang)" "$TMP/b" "special file"
fresh; put index.html; put .secret; mk "$TMP/b" index.html index.html .secret
refuses "a dot file" "$TMP/b" "dot file"
fresh; put index.html; mkdir "$TMP/b/.hid"; put .hid/x.js; mk "$TMP/b" index.html index.html .hid/x.js
refuses "a dot directory" "$TMP/b" "dot file"
fresh; put index.html; mk "$TMP/b" index.html index.html ../escape.txt
refuses "a .. segment" "$TMP/b" "dot segment"
fresh; put index.html; mk "$TMP/b" index.html index.html ./x.js
refuses "a . segment" "$TMP/b" "dot segment"
fresh; put index.html; mk "$TMP/b" index.html index.html /etc/hosts
refuses "an absolute path" "$TMP/b" "absolute"
fresh; put index.html; mk "$TMP/b" index.html index.html 'a//b.js'
refuses "an empty segment" "$TMP/b" "dot segment"
fresh; put index.html; put unlisted.js; mk "$TMP/b" other.html index.html
refuses "an entry not in files" "$TMP/b" "not in files"
fresh; put index.html; mk "$TMP/b" index.html index.html missing.js
refuses "a listed file that does not exist" "$TMP/b" "missing"
fresh; put index.html; put unlisted.js; mk "$TMP/b" index.html index.html
OUT=$(drv read "$TMP/b")
check "a file in the directory but not listed is never read (must remain allowed)" jq -e '.keys == ["/index.html"]' <<<"$OUT"
fresh; put index.html
check_many() { jq -n '{entry:"index.html",files:(["index.html"] + [range(0;256)|"f\(.).txt"])}' >"$TMP/b/bundle.json"; }
check_many
refuses "257 files" "$TMP/b" "more than 256"
fresh; put index.html; for i in $(seq 1 255); do put "f$i.txt" x; done
jq -n '{entry:"index.html",files:(["index.html"] + [range(1;256)|"f\(.).txt"])}' >"$TMP/b/bundle.json"
allows "exactly 256 files (must remain allowed)" "$TMP/b"
fresh; put index.html; truncate -s $((8 * 1024 * 1024 + 1)) "$TMP/b/big.bin"; mk "$TMP/b" index.html index.html big.bin
refuses "a file over 8 MiB" "$TMP/b" "is over"
fresh; put index.html; truncate -s $((8 * 1024 * 1024)) "$TMP/b/big.bin"; mk "$TMP/b" index.html index.html big.bin
allows "a file of exactly 8 MiB (must remain allowed)" "$TMP/b"
fresh; put index.html; for i in 1 2 3 4 5; do truncate -s $((8 * 1024 * 1024)) "$TMP/b/m$i.bin"; done
mk "$TMP/b" index.html index.html m1.bin m2.bin m3.bin m4.bin m5.bin
refuses "a total over 32 MiB" "$TMP/b" "in total"
fresh; put index.html; for i in 1 2 3; do truncate -s $((8 * 1024 * 1024)) "$TMP/b/m$i.bin"; done; truncate -s $((8 * 1024 * 1024 - 1)) "$TMP/b/m4.bin"
mk "$TMP/b" index.html index.html m1.bin m2.bin m3.bin m4.bin
allows "a total of exactly 32 MiB (must remain allowed)" "$TMP/b"
fresh; put index.html; echo '{bad' >"$TMP/b/bundle.json"
refuses "a bundle.json that is not JSON" "$TMP/b" "not valid JSON"
fresh; put index.html
refuses "a directory without bundle.json" "$TMP/b" "bundle.json"
fresh; put index.html; put a.txt; ln "$TMP/b/a.txt" "$TMP/outside-link"; mk "$TMP/b" index.html index.html a.txt
refuses "a hard link whose other name is outside the list" "$TMP/b" "hard link"
rm -f "$TMP/outside-link"
fresh; put index.html; put a.txt; ln "$TMP/b/a.txt" "$TMP/b/b.txt"; mk "$TMP/b" index.html index.html a.txt b.txt
allows "a hard link whose every name is listed (must remain allowed)" "$TMP/b"

# --- the manifest hash
fresh; put index.html 'one'; put app.js 'two'; mk "$TMP/b" index.html index.html app.js
H1=$(drv read "$TMP/b" | jq -r .sha256); H2=$(drv read "$TMP/b" | jq -r .sha256)
check "the manifest hash is stable" test "$H1" = "$H2"
check "bundle.sha256 equals the top-level sha256" jq -e '.same' < <(drv read "$TMP/b")
EXPECT=$(printf '/app.js\0%s\n/index.html\0%s\n' "$(printf two | shasum -a 256 | cut -d' ' -f1)" "$(printf one | shasum -a 256 | cut -d' ' -f1)" | shasum -a 256 | cut -d' ' -f1)
check "the hash is sha256 of the sorted key NUL filesha lines" test "$H1" = "$EXPECT"
put app.js 'twp'
H3=$(drv read "$TMP/b" | jq -r .sha256)
check "one changed byte changes the hash" test "$H1" != "$H3"
mk "$TMP/b" index.html app.js index.html
check "the listing order does not change the hash" test "$H3" = "$(drv read "$TMP/b" | jq -r .sha256)"

# --- the captured bytes are what is hashed
fresh; put index.html 'one'; put app.js 'two'; mk "$TMP/b" index.html index.html app.js
check "swapping a file for a symlink after the intake leaves the snapshot unchanged" test "$(drv snapshot "$TMP/b" "$TMP/b/app.js")" = UNCHANGED

# --- the recorded bundle is in manifest keys, in the order of the keys, and passes rawcheck
fresh; put index.html 'i'; put 'é.js' 'e'; put f.js 'f'; put 'a b.txt' 'a'
mk "$TMP/b" f.js f.js 'é.js' 'a b.txt'
OUT=$(drv read "$TMP/b")
check "listed paths equal the sorted keys" jq -e '.listed == .keys' <<<"$OUT"
check "bundle.entry equals the entry key" jq -e '.entry == "/f.js" and .entry == .entryKey' <<<"$OUT"
printf '%s' "$OUT" >"$TMP/view.json"
check "the bundle passes rawcheck.check_bundle" python3 -I - "$DIR" "$TMP/view.json" <<'PY2'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
from rawcheck import check_bundle
b = json.load(open(sys.argv[2]))["bundle"]
entry_sha = next(f["sha256"] for f in b["files"] if f["path"] == b["entry"])
check_bundle({"sha256": entry_sha, "bundle": b})
PY2

# keys bundle.mjs produces are canonical: every one passes rawcheck's key rule
fresh; put index.html 'i'; put 'é.js' 'e'; put 'a b.txt' 'a'; put 'icon@2x.png' 'i'; put 'a+b.js' 'p'; put 'p%q.css' 'c'; put '%2e%2e' 'd'
mk "$TMP/b" index.html index.html 'é.js' 'a b.txt' 'icon@2x.png' 'a+b.js' 'p%q.css' '%2e%2e'
drv read "$TMP/b" >"$TMP/view2.json"
check "bundle.mjs keys for a space, é, @, +, % and a %2e%2e name pass rawcheck.check_bundle" python3 -I - "$DIR" "$TMP/view2.json" <<'PY2'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
from rawcheck import check_bundle
b = json.load(open(sys.argv[2]))["bundle"]
entry_sha = next(f["sha256"] for f in b["files"] if f["path"] == b["entry"])
check_bundle({"sha256": entry_sha, "bundle": b})
PY2

# --- keys follow the URL parser: it leaves @ + , = ; & $ : [ ] | alone, so does the key
fresh; put index.html; put 'icon@2x.png' a; put 'a+b.js' b; put 'k,=;&$:[]|.txt' c
mk "$TMP/b" index.html index.html 'icon@2x.png' 'a+b.js' 'k,=;&$:[]|.txt'
OUT=$(drv read "$TMP/b")
check "@ and + stay in the key" jq -e '.keys | index("/icon@2x.png") and index("/a+b.js")' <<<"$OUT"
check ", = ; & $ : [ ] stay in the key and | is %7C (as Chromium requests it)" jq -e '.keys | index("/k,=;&$:[]%7C.txt")' <<<"$OUT"

# --- a single HTML file
fresh; put page.html '<p>solo</p>'; put secret.txt 'TOPSECRET'; put bundle.json '{"entry":"x","files":["secret.txt"]}'
OUT=$(drv read "$TMP/b/page.html")
check "a single file is keyed /artifact.html" jq -e '.entryKey == "/artifact.html" and .keys == ["/artifact.html"]' <<<"$OUT"
check "a single file never reads its siblings" bash -c '! grep -q TOPSECRET <<<"$0"' "$OUT"
check "a single file is served as html" jq -e '.types["/artifact.html"] == "text/html; charset=utf-8"' <<<"$OUT"
check "a single file lists its key /artifact.html" jq -e '.listed == ["/artifact.html"] and .entry == "/artifact.html"' <<<"$OUT"
put odd.txt 'plain'
check "a single file of any name is html" bash -c 'node "$0" read "$1/b/odd.txt" | jq -e ".types[\"/artifact.html\"] | startswith(\"text/html\")"' "$DRV" "$TMP"
check "a single file over 8 MiB is refused" bash -c 'truncate -s $((8*1024*1024+1)) "$1/b/big.html"; [ "$(node "$0" read "$1/b/big.html" | cut -c1-3)" = ERR ]' "$DRV" "$TMP"

# --- outputs overlap (the CLI check, exit 2 and nothing written)
fresh; put index.html 'one'; put app.js 'two'; mk "$TMP/b" index.html index.html app.js
ln -s "$TMP/b/app.js" "$TMP/sym-out"; ln -s "$TMP/b" "$TMP/rootlink"
mkdir -p "$TMP/out"
chk() { local rc=0; node "$CHECK" check "$@" >"$TMP/o" 2>"$TMP/e" || rc=$?; echo "$rc"; }
refuse_out() { local name=$1; shift; local rc; rc=$(chk "$@"); if [ "$rc" = 2 ]; then ok; else bad "$name: rc=$rc"; fi; }
refuse_out "--out equal to a bundle file" "$TMP/b" "$TMP/b/app.js"
refuse_out "--raw equal to a bundle file" "$TMP/b" "$TMP/out/u.json" "$TMP/b/index.html"
refuse_out "--out a symlink to a bundle file" "$TMP/b" "$TMP/sym-out"
check "--out a hard link made after the intake is refused by dev+ino" test "$(drv hardlink "$TMP/b" "$TMP/b/app.js" "$TMP/hard-out")" = REFUSED
check "--out a distinct file made after the intake stays allowed" test "$(drv hardlink "$TMP/b" "" "$TMP/fresh-out")" = ALLOWED
ln "$TMP/b/app.js" "$TMP/hard-out2"
refuse_out "a hard link that exists before the intake is refused by the intake" "$TMP/b" "$TMP/hard-out2"
rm -f "$TMP/hard-out2"
refuse_out "--out inside the root" "$TMP/b" "$TMP/b/new.json"
refuse_out "--out in a subdirectory of the root" "$TMP/b" "$TMP/b/sub/new.json"
refuse_out "--out through a symlinked root" "$TMP/b" "$TMP/rootlink/new.json"
printf x >"$TMP/b/app.js.tmp"
ln -s "$TMP/b/index.html" "$TMP/out/u.json.tmp"
refuse_out "the <out>.tmp name is a symlink to a bundle file" "$TMP/b" "$TMP/out/u.json"
rm "$TMP/out/u.json.tmp" "$TMP/b/app.js.tmp"
refuse_out "the <out>.tmp name sits inside the root" "$TMP/b" "$TMP/b/x"
ln -s "$TMP/b/index.html" "$TMP/dangling-parent"
refuse_out "a dangling symlink whose target is a bundle file" "$TMP/b" "$TMP/dangling-parent"
check "refused outputs write nothing" test ! -e "$TMP/b/new.json"
rc=$(chk "$TMP/b" "$TMP/out/u.json" "$TMP/out/r.json"); if [ "$rc" = 0 ]; then ok; else bad "distinct output allowed rc=$rc $(cat "$TMP/e")"; fi
check "an output beside the root with a similar prefix stays allowed" test "$(chk "$TMP/b" "$TMP/b2.json")" = 0
mkdir -p "$TMP/b/sub" "$TMP/other/plain"; ln -s "$TMP/b/sub" "$TMP/other/link"
refuse_out "--out through a symlink then .. lands in the root" "$TMP/b" "$TMP/other/link/../new.json"
check "--out through a plain directory then .. stays allowed" test "$(chk "$TMP/b" "$TMP/other/plain/../ok.json")" = 0
refuse_out "--out equal to bundle.json" "$TMP/b" "$TMP/b/bundle.json"
ln -s "$TMP/b/bundle.json" "$TMP/sym-manifest"
refuse_out "--out a symlink to bundle.json" "$TMP/b" "$TMP/sym-manifest"
ln "$TMP/b/bundle.json" "$TMP/hard-manifest"
refuse_out "--out a hard link to bundle.json that exists before the intake" "$TMP/b" "$TMP/hard-manifest"
rm -f "$TMP/hard-manifest"
check "--out a hard link to bundle.json made after the intake is refused by dev+ino" test "$(drv hardlink "$TMP/b" "$TMP/b/bundle.json" "$TMP/hard-manifest2")" = REFUSED
check "bundle.json is intact after those refusals" jq -e '.entry' "$TMP/b/bundle.json"
check "bundle.json is still not served" bash -c '! node "$0" read "$1/b" | jq -e ".keys | index(\"/bundle.json\")"' "$DRV" "$TMP"
check "a single file: --out equal to it is refused" test "$(chk "$TMP/b/index.html" "$TMP/b/index.html")" = 2
check "a single file: an output in its directory stays allowed" test "$(chk "$TMP/b/index.html" "$TMP/b/out.json")" = 0

# --- the filesystem may fold case and Unicode normalisation: a listed name is exactly a directory entry
touch "$TMP/ProbeCase"; FOLDS_CASE=no; [ -e "$TMP/probecase" ] && FOLDS_CASE=yes
NFC=$(printf 'caf\303\251'); NFD=$(printf 'cafe\314\201'); touch "$TMP/$NFC"; FOLDS_NORM=no; [ -e "$TMP/$NFD" ] && FOLDS_NORM=yes
echo "bundle.test: this filesystem folds case: $FOLDS_CASE; folds Unicode normalisation: $FOLDS_NORM" >&2
fresh; put x.txt 'a'; put index.html 'i'; mk "$TMP/b" index.html index.html X.txt
refuses "a listed name whose spelling differs from the directory entry (case)" "$TMP/b" X.txt
fresh; put index.html 'i'; mk "$TMP/b" index.html index.html Bundle.json
refuses "listing Bundle.json never serves the manifest" "$TMP/b" "Bundle.json"
fresh; put index.html 'i'; mk "$TMP/b" index.html index.html bundle.json
refuses "listing bundle.json itself is refused" "$TMP/b" "manifest"
fresh; put index.html 'i'; put sub/deep/ok.txt 'o'; mk "$TMP/b" index.html index.html sub/deep/ok.txt
allows "an exact-case listed name and a nested listed subdirectory stay allowed" "$TMP/b"
if [ "$FOLDS_CASE" = yes ]; then
  fresh; put index.html 'i'; printf 'OUTSIDE' >"$TMP/outside.txt"; ln "$TMP/outside.txt" "$TMP/b/x.txt"; mk "$TMP/b" index.html index.html x.txt X.txt
  refuses "a hard link to an outside file listed under two case spellings" "$TMP/b" "X.txt"
  fresh; put index.html 'i'; mk "$TMP/b" index.html index.html
  refuse_out "--out inside the root through a different case spelling of the root" "$TMP/b" "$TMP/B/units.json"
else
  echo "bundle.test: SKIPPED the case-folding reproductions (this filesystem is case-sensitive)" >&2
fi
if [ "$FOLDS_NORM" = yes ]; then
  fresh; put index.html 'i'; printf 'OUTSIDE' >"$TMP/outside2.txt"; ln "$TMP/outside2.txt" "$TMP/b/$NFC.txt"; mk "$TMP/b" index.html index.html "$NFC.txt" "$NFD.txt"
  refuses "a hard link to an outside file listed in NFC and in NFD" "$TMP/b" ".txt"
else
  echo "bundle.test: SKIPPED the normalisation reproductions (this filesystem keeps Unicode forms apart)" >&2
fi
rm -f "$TMP/outside.txt" "$TMP/outside2.txt"

# --- artifact-extract: a bundle refusal exits 2 before node runs, a file keeps working
EXTRACT="$DIR/artifact-extract"
mkdir -p "$TMP/binmark"
printf '#!/bin/sh\ncase "$1" in *bundle.mjs) exit 0 ;; esac\ntouch "%s/node-ran"\nexit 4\n' "$TMP" >"$TMP/binmark/node"; chmod +x "$TMP/binmark/node"
REAL_NODE=$(command -v node)
ex() { local rc=0; PATH="$TMP/binmark:$PATH" sh "$EXTRACT" "$@" >"$TMP/o" 2>"$TMP/e" || rc=$?; echo "$rc"; }
ex_real() { local rc=0; sh "$EXTRACT" "$@" >"$TMP/o" 2>"$TMP/e" || rc=$?; echo "$rc"; }
rm -f "$TMP/node-ran"
check "extract: a directory without bundle.json exits 2" test "$(ex "$TMP" --out "$TMP/o.json")" = 2
fresh; put index.html 'one'; mk "$TMP/b" index.html index.html
ln -s index.html "$TMP/b/l.html"; mk "$TMP/b" index.html index.html l.html
check "extract: a bundle with a symlink exits 2" test "$(ex_real "$TMP/b" --out "$TMP/o.json")" = 2
check "extract: the refusal names the file on stderr" grep -q "l.html" "$TMP/e"
mk "$TMP/b" index.html index.html
check "extract: --out inside the bundle root exits 2" test "$(ex_real "$TMP/b" --out "$TMP/b/o.json")" = 2
check "extract: --raw equal to a bundle file exits 2" test "$(ex_real "$TMP/b" --out "$TMP/o.json" --raw "$TMP/b/index.html")" = 2
check "extract: nothing was written" test ! -e "$TMP/o.json"
check "extract: the bundle intact" grep -q one "$TMP/b/index.html"
check "extract: node (collect) never ran for a refusal" test ! -e "$TMP/node-ran"
check "extract: a valid bundle reaches the collector (must remain allowed)" test "$(ex "$TMP/b" --out "$TMP/o.json")" = 4
check "extract: that run reached node" test -e "$TMP/node-ran"

# a single file: the <out>.tmp rule applies too (a symlink beside --out must not reach the artifact)
fresh; put solo.html 'solo bytes'; mkdir -p "$TMP/sout"; ln -s "$TMP/b/solo.html" "$TMP/sout/u.json.tmp"
rm -f "$TMP/node-ran"
check "extract: a single file whose <out>.tmp is a symlink to it exits 2" test "$(ex_real "$TMP/b/solo.html" --out "$TMP/sout/u.json")" = 2
check "extract: that refusal wrote no output" test ! -e "$TMP/sout/u.json"
check "extract: the single file is intact" grep -q "solo bytes" "$TMP/b/solo.html"
rm -f "$TMP/sout/u.json.tmp"
check "extract: a single file with a plain --out reaches the collector (must remain allowed)" test "$(ex "$TMP/b/solo.html" --out "$TMP/sout/u.json")" = 4

# --timeout is passed through to collect.mjs (the watchdog), and a bad value is the collector's usage error
mkdir -p "$TMP/binargs"
printf '#!/bin/sh\ncase "$1" in *bundle.mjs) exit 0 ;; esac\necho "$@" >"%s/collect-args"\nexit 4\n' "$TMP" >"$TMP/binargs/node"; chmod +x "$TMP/binargs/node"
fresh; put solo.html 'solo'; rm -f "$TMP/collect-args"
rc=0; PATH="$TMP/binargs:$PATH" sh "$EXTRACT" "$TMP/b/solo.html" --out "$TMP/to.json" --timeout 77 >/dev/null 2>&1 || rc=$?
check "extract: --timeout 77 reaches collect.mjs" grep -q -- "--timeout 77" "$TMP/collect-args"
rm -f "$TMP/collect-args"
rm -f "$TMP/collect-args"
rc=0; PATH="$TMP/binargs:$PATH" sh "$EXTRACT" "$TMP/b/solo.html" --out "$TMP/to.json" --load-timeout 4000 >/dev/null 2>&1 || rc=$?
check "extract: --load-timeout 4000 reaches collect.mjs" grep -q -- "--load-timeout 4000" "$TMP/collect-args"
rm -f "$TMP/collect-args"
rc=0; PATH="$TMP/binargs:$PATH" sh "$EXTRACT" "$TMP/b/solo.html" --out "$TMP/to.json" >/dev/null 2>&1 || rc=$?
check "extract: the stub collector was reached (its args file exists), so the negated checks below read this run" test -f "$TMP/collect-args"
check "extract: without --timeout none is passed (the collector's default of 600 s applies)" bash -c '! grep -q -- "--timeout" "$0"' "$TMP/collect-args"
check "extract: without --no-sandbox none is passed (the collector's sandbox default applies)" bash -c '! grep -q -- "--no-sandbox" "$0"' "$TMP/collect-args"
rc=0; PATH="$TMP/binargs:$PATH" sh "$EXTRACT" "$TMP/b/solo.html" --out "$TMP/to.json" --no-sandbox >/dev/null 2>&1 || rc=$?
check "extract: --no-sandbox reaches collect.mjs" grep -q -- "--no-sandbox" "$TMP/collect-args"
check "extract: --timeout needs a value" test "$(ex_real "$TMP/b/solo.html" --out "$TMP/to.json" --timeout)" = 2

echo "bundle.test.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
