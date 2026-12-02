# Quite Note UI Smoke Report

Result: **PASS**

| Case | Result | ms | Selector | Evidence / reason |
|---|---|---:|---|---|
| permissions.accessibility | PASS | 1182 | `` | recordings/ui-recording.mov |
| launch | PASS | 4074 | `` | screenshots/launch-1796240484.png (main 520x640 panel exposed via cgwindow; status menu item 剪贴板历史 discoverable (menu stays open; later suites tolerate it); storage=/tmp/quitenote-ui-smoke/ui-20261202-194115-0c30af82) |
| flash-notes | PASS | 735 | `` | screenshots/flash-notes-1796240485.png (main 520x640 panel exposed) |
| clipboard | PASS | 1787 | `` | screenshots/clipboard-1796240487.png (clipboard 760x520 panel exposed) |
| launcher | PASS | 3330 | `` | screenshots/launcher-1796240490.png (launcher panel exposed) |
| settings | PASS | 8276 | `` | screenshots/settings-1796240499.png (settings overlay visible in 520x640 panel, tab bar AX-reachable, clipboard tab switch verified by content markers, closed; open-frame=screenshots/settings-open-1796240497.png (dismissed quick panels first: launcher/clipboard panels)) |
| devcore | PASS | 692 | `` | screenshots/devcore-1796240499.png (DevCore storage isolation available) |
| screenshot-toolbar | PASS | 37746 | `` | screenshots/screenshot-toolbar-1796240537.png (toolbar ok: 右缘换工具高亮 874→640（贴边让位 -233pt）、居中换工具高亮 370→370 未横跳；录制钮 1332/1062 均屏内；frames=screenshot-toolbar-frame-stage1_default-1796240508.png,screenshot-toolbar-frame-stage2_widened-1796240514.png,screenshot-toolbar-frame-stage3_mid_default-1796240526.png,screenshot-toolbar-frame-stage4_mid_text-1796240532.png) |
| cleanup | PASS | 796 | `` | screenshots/cleanup-1796240538.png (production pids: none) |
