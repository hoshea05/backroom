export T_HOME="$(cygpath -m "$RUNNER_TEMP")/keytest" T_USER="$(cygpath -m "$RUNNER_TEMP")/keyuser"
mkdir -p "$T_HOME" old && cd old && npm init -y >/dev/null && npm i electron@33.4.11 2>&1 | tail -1 && cp ../../trial/seal.js . && npx electron seal.js; cd ..
echo "keys file: $(cut -c1-30 "$T_HOME/.claude-ds/backroom-keys.json")"
# A claude installed by npm is a .cmd file.
mkdir -p "$T_HOME/bin dir"; printf '@echo off\r\nnode "%s" %%*\r\n' "$(cygpath -w "$PWD/test/fixtures/fake-claude.js")" > "$T_HOME/bin dir/claude.cmd"
cat > "$T_HOME/js.js" <<'J'
(async()=>{const s=(m)=>new Promise(r=>setTimeout(r,m));const ta=document.getElementById('composer');ta.value='hello';ta.dispatchEvent(new Event('input',{bubbles:true}));document.getElementById('send-btn').click();await s(4000);return document.getElementById('chat-scroll').innerText})();
J
BACKROOM_HOME="$T_HOME" BACKROOM_PREFS='{"activeProvider":"P"}' BACKROOM_CLAUDE_PATH="$T_HOME/bin dir/claude.cmd" FAKE_ARGS_FILE="$T_HOME/args.jsonl" FAKE_SESSION_ID=random BACKROOM_CAPTURE="$T_HOME/k.png" BACKROOM_CAPTURE_JS="$T_HOME/js.js" npx electron . --user-data-dir="$T_USER" 2>&1 | tail -5
grep -q '"envKey":"sample-key-42"' "$T_HOME/args.jsonl" && echo KEY OK || { echo KEY FAILED; cat "$T_USER/backroom-main.log"; cut -c1-600 "$T_HOME/args.jsonl"; }
node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n").map(JSON.parse)[0];console.log("ARGS",l.args.length,JSON.stringify(l.args).slice(0,900))' "$T_HOME/args.jsonl"
