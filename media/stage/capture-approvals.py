#!/usr/bin/python3
# No "requesting to bypass the system private window picker" prompt on the stage:
# replayd asks again once an app's approval is due (monthly), and the prompt
# landed in the middle of takes. Marks Topkit Dev (by path and, since macOS
# 26.6, by bundle id) and the guest agent as just approved, far into the future.
# Run by guest-setup.sh and before every take (stage.rb ready); replayd reads it
# on restart.
#   capture-approvals.py ~/Library/Group\ Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist
import datetime
import glob
import plistlib
import sys

p = sys.argv[1]
try:
    d = plistlib.load(open(p, "rb"))
except Exception:
    d = {}
far = datetime.datetime(2100, 1, 1)
keys = ["/Applications/Topkit Dev.app/Contents/MacOS/Topkit Dev", "com.topkit.app.dev"]
keys += glob.glob("/opt/homebrew/Cellar/tart-guest-agent/*/bin/tart-guest-agent")
for k in keys:
    e = d.get(k) if isinstance(d.get(k), dict) else {}
    e.update({"kScreenCaptureApprovalLastAlerted": far, "kScreenCaptureApprovalLastUsed": far,
              "kScreenCapturePrivacyHintDate": far, "kScreenCapturePrivacyHintPolicy": 2592000 * 1000})
    e.pop("kScreenCaptureAlertableUsageCount", None)
    d[k] = e
plistlib.dump(d, open(p, "wb"))
