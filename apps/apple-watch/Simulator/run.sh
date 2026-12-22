#!/bin/bash
# Checks the Apple Watch app on a simulator of its own, against the real
# server: see README.md.
#   run.sh ["Apple Watch SE 3 (40mm)" [-only-testing:BittyScenarios/Scenarios/test01Ask ...]]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=$(dirname "$here")
server=$app/../server
work=$app/build/simulator
model=${1:-Apple Watch Series 11 (46mm)}
[ $# -gt 0 ] && shift

for tool in uv xcodegen xcodebuild; do
  command -v $tool >/dev/null || { echo "$tool is missing: see README.md" >&2; exit 1; }
done
answers() { nc -z 127.0.0.1 "$1" >/dev/null 2>&1; }
for port in 8650 8651 8652 8653 8654 8655 8660; do
  if answers $port; then echo "port $port is in use" >&2; exit 1; fi
done

# fresh each run but for what Xcode built
rm -rf "$work/state" "$work/shots" "$work/audio"
mkdir -p "$work/state/server" "$work/shots" "$work/audio" "$work/apple-watch" "$work/watch/app/src/main/assets"
rsync -a --delete --exclude build --exclude .build --exclude Bitty.xcodeproj --exclude Local.xcconfig "$app/" "$work/apple-watch/"
rsync -a --delete "$app/../watch/app/src/main/assets/face" "$app/../watch/app/src/main/assets/face-tall" "$work/watch/app/src/main/assets/"

device=
pids=()
finish() {
  local result=$?
  set +e # each step whatever became of the one before
  trap - EXIT INT TERM
  [ ${#pids[@]} -gt 0 ] && kill "${pids[@]}" 2>/dev/null
  if [ -n "$device" ]; then
    xcrun simctl shutdown "$device" 2>/dev/null # it may not have booted
    xcrun simctl delete "$device"
  fi
  exit $result
}
trap finish EXIT
trap 'exit 130' INT TERM
device=$(xcrun simctl create "Bitty check" "$model")

# the words don't matter (the stand-in worker says what it "heard"), their two
# seconds or so do; 48 kHz float is what the microphone's tap is given
say -o "$work/audio/speech.aiff" "Could you turn on the lamp in the study"
afconvert -f caff -d LEF32@48000 -c 1 "$work/audio/speech.aiff" "$work/audio/speech.caf"
python3 - "$work/audio/quiet.wav" <<'PY'
import sys, wave
with wave.open(sys.argv[1], "wb") as quiet:
    quiet.setnchannels(1)
    quiet.setsampwidth(2)
    quiet.setframerate(48000)
    quiet.writeframes(bytes(2 * 48000 * 2))
PY

cd "$work/state"
echo check > token
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out apns.p8
# nothing of a server set up in this shell reaches the test server: with its
# recordings' folder or its database, it would tidy up what's really there
for name in "${!BITTY_@}"; do unset "$name"; done
export BITTY_CHECK_DIR=$work/state BITTY_CHECK_DEVICE=$device
python() { exec uv run --quiet --project "$server" python "$@"; }
python "$here/standins.py" > standins.log 2>&1 &
pids+=($!)
export BITTY_PUBLIC_URL=http://localhost:8650 BITTY_HOST=127.0.0.1 BITTY_PORT=8650 BITTY_STATE_DIR=$work/state/server TZ=UTC
export BITTY_ASSISTANT=hermes BITTY_HERMES_URL=http://127.0.0.1:8651 BITTY_HERMES_KEY_FILE=$work/state/token
export BITTY_WORKER_URL=http://127.0.0.1:8653 BITTY_WORKER_TOKEN_FILE=$work/state/token
export BITTY_HOME_ASSISTANT_URL=http://127.0.0.1:8654 BITTY_HOME_ASSISTANT_TOKEN_FILE=$work/state/token
export BITTY_APNS_KEY_FILE=$work/state/apns.p8 BITTY_APNS_KEY_ID=ABCDE12345 BITTY_APNS_TEAM_ID=TEAM123456 BITTY_APNS_TOPIC=com.example.bitty
# the server as it is, but for where Apple's push service is, and its limit of
# a silent push every 20 minutes, which the tests' own changes would use up
python -c 'from bitty_server import apns, app, push
apns.HOSTS["sandbox"] = "http://127.0.0.1:8652"
push.APPLE_NUDGE_EVERY = 0
app.main()' > server.log 2>&1 &
pids+=($!)
# a minute: the first run makes the server's environment
for _ in $(seq 60); do
  answers 8650 && answers 8660 && break
  sleep 1
done
if ! { answers 8650 && answers 8660; }; then
  tail -5 standins.log server.log >&2
  exit 1
fi
token=$(cat server/dashboard_token)
agent=$(curl -fsS -H "Authorization: Bearer $token" -H 'X-Bitty-Console: 1' -H 'Content-Type: application/json' \
  -d '{"name":"Studio"}' localhost:8650/v1/console/computers | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')

cd "$work/apple-watch"
python3 Simulator/patch.py
cp Simulator/scenarios.yml .
xcodegen generate --quiet --spec scenarios.yml
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b >/dev/null
# asked for only by a scenario that listens: run without one, a check of the
# microphone would wait for the answer forever
xcrun simctl privacy "$device" grant microphone com.example.bitty
sleep 60 # a new simulator is still setting itself up, and misses taps meanwhile

# xcodebuild hands the tests what's named TEST_RUNNER_…
export TEST_RUNNER_BITTY_TOKEN=$token TEST_RUNNER_BITTY_AGENT=$agent
TEST_RUNNER_BITTY_CONNECTOR=$(cat "$work/state/server/connector_token")
export TEST_RUNNER_BITTY_CONNECTOR TEST_RUNNER_BITTY_SHOTS=$work/shots TEST_RUNNER_BITTY_AUDIO=$work/audio TEST_RUNNER_BITTY_CHECK_DIR=$work/state
result=0
# the longest scenario takes under two minutes: one still going after five hangs
xcodebuild -project BittyCheck.xcodeproj -scheme BittyCheck -destination "id=$device" -derivedDataPath "$work/derived" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 300 "$@" test > "$work/xcodebuild.log" 2>&1 || result=$?
grep -E ": error: |^Test Case.*(passed|failed|skipped)" "$work/xcodebuild.log" || true
echo "$model: $([ $result = 0 ] && echo passed || echo FAILED). Screenshots: $work/shots. Log: $work/xcodebuild.log"
exit $result
