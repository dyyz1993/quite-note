# Quite Note UI Smoke Report

Result: **PASS**

| Case | Result | ms | Selector | Evidence / reason |
|---|---|---:|---|---|
| permissions.accessibility | PASS | 1192 | `` | recordings/ui-recording.mov |
| launch | PASS | 4605 | `` | screenshots/launch-1796229475.png (main 520x640 panel exposed via cgwindow; status menu item 剪贴板历史 discoverable (menu stays open; later suites tolerate it); storage=/tmp/quitenote-ui-smoke/ui-20261202-163745-21cb24a6) |
| flash-notes | PASS | 704 | `` | screenshots/flash-notes-1796229476.png (main 520x640 panel exposed) |
| clipboard | PASS | 1913 | `` | screenshots/clipboard-1796229478.png (clipboard 760x520 panel exposed) |
| launcher | PASS | 3310 | `` | screenshots/launcher-1796229481.png (launcher panel exposed) |
| settings | PASS | 8576 | `` | screenshots/settings-1796229490.png (settings overlay visible in 520x640 panel, tab bar AX-reachable, clipboard tab switch verified by content markers, closed; open-frame=screenshots/settings-open-1796229488.png (dismissed quick panels first: launcher/clipboard panels)) |
| devcore | PASS | 665 | `` | screenshots/devcore-1796229490.png (DevCore storage isolation available) |
| screenshot-toolbar | PASS | 38057 | `` | screenshots/screenshot-toolbar-1796229528.png (toolbar ok: 右缘换工具高亮 874→640（贴边让位 -233pt）、居中换工具高亮 370→370 未横跳；录制钮 1332/1062 均屏内；frames=screenshot-toolbar-frame-stage1_default-1796229499.png,screenshot-toolbar-frame-stage2_widened-1796229505.png,screenshot-toolbar-frame-stage3_mid_default-1796229517.png,screenshot-toolbar-frame-stage4_mid_text-1796229523.png) |
| cleanup | PASS | 839 | `` | screenshots/cleanup-1796229529.png (production pids: none) |
