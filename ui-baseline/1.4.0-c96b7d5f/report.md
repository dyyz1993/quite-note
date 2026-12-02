# Quite Note UI Smoke Report

Result: **PASS**

| Case | Result | ms | Selector | Evidence / reason |
|---|---|---:|---|---|
| permissions.accessibility | PASS | 1236 | `` | recordings/ui-recording.mov |
| launch | PASS | 4183 | `` | screenshots/launch-1796255155.png (main 520x640 panel exposed via cgwindow; status menu item 剪贴板历史 discoverable (menu stays open; later suites tolerate it); storage=/tmp/quitenote-ui-smoke/ui-20261202-234545-c96b7d5f) |
| flash-notes | PASS | 726 | `` | screenshots/flash-notes-1796255156.png (main 520x640 panel exposed) |
| clipboard | PASS | 1767 | `` | screenshots/clipboard-1796255157.png (clipboard 760x520 panel exposed) |
| launcher | PASS | 3306 | `` | screenshots/launcher-1796255161.png (launcher panel exposed) |
| settings | PASS | 8194 | `` | screenshots/settings-1796255169.png (settings overlay visible in 520x640 panel, tab bar AX-reachable, clipboard tab switch verified by content markers, closed; open-frame=screenshots/settings-open-1796255168.png (dismissed quick panels first: launcher/clipboard panels)) |
| devcore | PASS | 678 | `` | screenshots/devcore-1796255170.png (DevCore storage isolation available) |
| screenshot-toolbar | PASS | 37912 | `` | screenshots/screenshot-toolbar-1796255207.png (toolbar ok: 右缘换工具高亮 874→640（贴边让位 -233pt）、居中换工具高亮 370→370 未横跳；录制钮 1332/1062 均屏内；frames=screenshot-toolbar-frame-stage1_default-1796255178.png,screenshot-toolbar-frame-stage2_widened-1796255184.png,screenshot-toolbar-frame-stage3_mid_default-1796255196.png,screenshot-toolbar-frame-stage4_mid_text-1796255203.png) |
| cleanup | PASS | 806 | `` | screenshots/cleanup-1796255208.png (production pids: none) |
