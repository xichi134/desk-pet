#!/bin/bash
# 在 Mac 上把安装包从头到尾用一遍，结果写进 $1：report.txt（逐项通过 / 失败）、截图、日志。
# 要测的安装包在 candidate.txt：第一行下载地址，第二行 SHA-256。
set -u
cd "$(dirname "$0")"
OUT=$1
mkdir -p "$OUT"
REPORT=$OUT/report.txt
APP=/Applications/DESK.app
BIN=$APP/Contents/MacOS/DESK
RES=$APP/Contents/Resources
failed=0
ok() { echo "通过  $1" | tee -a "$REPORT"; }
bad() { echo "失败  $1" | tee -a "$REPORT"; failed=1; }
note() { echo "说明  $1" | tee -a "$REPORT"; }
try() { local name=$1; shift; if "$@" > "$OUT/last.log" 2>&1; then ok "$name"; else bad "$name"; sed 's/^/      /' "$OUT/last.log" | tail -25 | tee -a "$REPORT"; fi; }
shot() { screencapture -x "$OUT/$1.png" 2>> "$OUT/screencapture.log" || note "截不了图：$1"; }
within() {   # within 秒数 命令…：超时就杀掉，返回 124
    local limit=$1; shift
    "$@" & local pid=$!
    for ((i = 0; i < limit * 2; i++)); do kill -0 $pid 2>/dev/null || { wait $pid; return $?; }; sleep .5; done
    kill -9 $pid 2>/dev/null; return 124
}
cat > "$OUT/../windows.swift" <<'S'
import CoreGraphics
import Foundation
let pid = Int(CommandLine.arguments.dropFirst().first ?? "") ?? -1
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in all where (w[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == pid {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let wide = (b["Width"] as? NSNumber)?.intValue ?? 0, high = (b["Height"] as? NSNumber)?.intValue ?? 0
    if high > 30 { print("layer", w[kCGWindowLayer as String] ?? "?", "size", wide, high) }     // 菜单栏图标不算
}
S
swiftc -o "$OUT/../windows" "$OUT/../windows.swift" > "$OUT/swiftc.log" 2>&1 || bad "数窗口的小工具没编出来"
windows() { "$OUT/../windows" "$(pgrep -x DESK | head -1)" 2>> "$OUT/windows.log"; }     # 屏幕上属于 DESK 的窗口
stop() { pkill -TERM -x DESK; for _ in $(seq 20); do pgrep -x DESK > /dev/null || return 0; sleep .5; done; pkill -KILL -x DESK; return 1; }

note "$(sw_vers -productName) $(sw_vers -productVersion)，$(uname -m)，$(sysctl -n machdep.cpu.brand_string)"
URL=$(sed -n 1p candidate.txt) SUM=$(sed -n 2p candidate.txt)
DMG=${RUNNER_TEMP:-/tmp}/$(basename "$URL")

# ── 装 ──
try "下载安装包" curl -fsSL --retry 3 -o "$DMG" "$URL"
[ "$(shasum -a 256 "$DMG" | cut -d' ' -f1)" = "$SUM" ] && ok "校验值一致" || { bad "校验值不对"; exit 1; }
MNT=$(mktemp -d)
try "DMG 能挂上" hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG"
ls -la "$MNT" > "$OUT/dmg.txt"
try "拷进「应用程序」" ditto "$MNT/DESK.app" "$APP"
hdiutil detach "$MNT" > /dev/null 2>&1
try "签名完整" codesign --verify --deep --strict --verbose=2 "$APP"
xattr -w com.apple.quarantine "0081;00000000;Safari;" "$APP"
note "系统拦截（没买苹果证书，预期会拦）：$(spctl -a -vv "$APP" 2>&1 | tr '\n' ' ')"
xattr -dr com.apple.quarantine "$APP"          # 等于用户点了「仍要打开」

# ── 自检：逐页打开宠物中心、小游戏、社交窗口 ──
tour() {
    DESKPET_SMOKE_SHOTS="$OUT/pages-$1" within 150 "$BIN" --smoke-test 45 > "$OUT/smoke-$1.log" 2>&1
    local code=$?
    [ $code = 0 ] && ok "自检（逐页打开所有界面，${2}）" || { bad "自检退出码 ${code}（${2}）"; tail -40 "$OUT/smoke-$1.log" | sed 's/^/      /' | tee -a "$REPORT"; }
}
tour light 浅色
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' > /dev/null 2>&1 || defaults write -g AppleInterfaceStyle Dark
sleep 2
tour dark 深色
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' > /dev/null 2>&1 || defaults delete -g AppleInterfaceStyle

# ── 像玩家那样双击打开 ──
open "$APP"
sleep 15
pgrep -x DESK > /dev/null && ok "双击打开后一直开着" || bad "双击打开后没在运行"
windows > "$OUT/windows-first.txt"; [ -s "$OUT/windows-first.txt" ] && ok "屏幕上有它的窗口" || bad "屏幕上没有它的窗口"
shot first-open
stop && ok "能正常退出" || bad "退出要强杀"

# ── 测试模式：不登录，直接有一只 ──
open "$APP" --args --test
sleep 15
osascript -e 'tell application "Finder" to activate' > /dev/null 2>&1; sleep 2
windows > "$OUT/windows-pet.txt"; [ -s "$OUT/windows-pet.txt" ] && ok "别的程序在最前面时宠物也看得见" || bad "宠物不在屏幕上"
shot pet
before=$(wc -l < "$OUT/windows-pet.txt")
osascript -e 'tell application "System Events" to keystroke "h" using {control down, option down}' > "$OUT/hotkey.log" 2>&1 || note "这台机器不让模拟按键：$(cat "$OUT/hotkey.log")"
sleep 3
windows > "$OUT/windows-hidden.txt"; shot hidden
after=$(wc -l < "$OUT/windows-hidden.txt")
[ "$after" -lt "$before" ] && ok "Control+Option+H 藏好（窗口 $before → ${after}）" || note "按 Control+Option+H 后窗口 $before → $after"
osascript -e 'tell application "System Events" to keystroke "h" using {control down, option down}' >> "$OUT/hotkey.log" 2>&1
sleep 3
windows > "$OUT/windows-back.txt"; shot back
note "再按一次后窗口 $(wc -l < "$OUT/windows-back.txt") 个"
sleep 25
top -l 2 -s 10 -pid "$(pgrep -x DESK | head -1)" -stats pid,cpu,mem | tail -1 | awk '{printf "说明  闲着时 CPU %s%%，内存 %s\n", $2, $3}' | tee -a "$REPORT"
stop || bad "测试模式退出要强杀"
SAVE=$(find "$HOME/Library/Application Support" -name save.json -path "*desk*" | head -5)
[ -n "$SAVE" ] && ok "存档写进了「资源库」" || bad "找不到存档"

# ── 几处 Mac 专有的代码 ──
export PYTHONPATH="$RES/app:$RES/site" PYTHONDONTWRITEBYTECODE=1
python3 - > "$OUT/native.log" 2>&1 <<'P'
import sys, subprocess, plistlib
sys.frozen = True
sys.executable = "/Applications/DESK.app/Contents/MacOS/DESK"
def item(name, work):
    try:
        got = work()
        print(("通过  " if got else "失败  ") + name + ("" if got is True or not got else f"（{got}）"))
    except Exception as error:
        print(f"失败  {name}（{type(error).__name__}: {error}）")
from deskpet.core import autostart, idle
def away():
    s = idle.seconds()
    return f"{s:.0f} 秒" if s is not None else False
item("问得到电脑多久没人动", away)
def login_item():
    autostart.set_enabled(True)
    path = autostart.agent_path()
    args = plistlib.loads(path.read_bytes())["ProgramArguments"]
    good = autostart.is_enabled() and args[0] == sys.executable and subprocess.run(["plutil", "-lint", str(path)]).returncode == 0
    autostart.set_enabled(False)
    return good and not autostart.is_enabled()
item("开机启动项能开能关", login_item)
def chain():
    import keyring
    keyring.set_password("desk-check", "a", "b")
    got = keyring.get_password("desk-check", "a") == "b"
    keyring.delete_password("desk-check", "a")
    return got and type(keyring.get_keyring()).__module__
item("登录信息能存进钥匙串", chain)
P
grep -E "^(通过|失败)" "$OUT/native.log" | tee -a "$REPORT"
grep -q "^失败" "$OUT/native.log" && failed=1
grep -qE "^(通过|失败)" "$OUT/native.log" || { bad "Mac 专有代码没跑起来"; tail -15 "$OUT/native.log" | tee -a "$REPORT"; }

# ── 自动更新：开着的时候换成新版 ──
UP=$(mktemp -d)
cp "$DMG" "$UP/DESK-new.dmg"
if python3 -c "import sys; from deskpet.core.updater import MAC_UPDATE; open(sys.argv[1], 'w').write(MAC_UPDATE)" "$UP/apply-update.sh" 2>> "$OUT/native.log"; then
    chmod 700 "$UP/apply-update.sh"
    open "$APP" --args --test; sleep 6
    touch "$RES/old-version-file"
    within 90 "$UP/apply-update.sh" "$(pgrep -x DESK | head -1)" "$UP/DESK-new.dmg" "$APP" > "$OUT/update.log" 2>&1 &
    waiting=$!
    sleep 2; stop
    wait $waiting
    code=$?
    sleep 8
    [ $code = 0 ] && [ ! -e "$RES/old-version-file" ] && [ ! -e "$APP.old" ] && ok "换成新版（整个换掉，不留老文件）" || { bad "换新版没成（${code}）"; tail -20 "$OUT/update.log" | tee -a "$REPORT"; }
    pgrep -x DESK > /dev/null && ok "换完自己重新打开" || bad "换完没有重新打开"
    shot after-update
    stop
else
    bad "取不到更新脚本"
fi
try "跑完以后签名还完整" codesign --verify --deep --strict "$APP"

# ── 收尾 ──
mkdir -p "$OUT/logs"
find "$HOME/Library" -path "*desk*" -name "*.log" -size -2M -exec cp {} "$OUT/logs/" \; 2>/dev/null
find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -iname "*DESK*" -exec cp {} "$OUT/logs/" \; 2>/dev/null
ls "$OUT/logs" | grep -qiE "\.(ips|crash)$" && bad "系统记下了崩溃报告" || ok "没有崩溃报告"
grep -lE "Traceback" "$OUT"/*.log "$OUT"/logs/* 2>/dev/null | while read -r f; do note "日志里有报错：$(basename "$f")"; done
rm -f "$OUT/last.log"
exit $failed
