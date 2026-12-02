# Quite Note UI Smoke Report

Result: **PASS**

| Case | Result | ms | Selector | Evidence / reason |
|---|---|---:|---|---|
| permissions.accessibility | PASS | 1201 | `` | recordings/ui-recording.mov |
| launch | PASS | 4164 | `` | screenshots/launch-1796239742.png (main 520x640 panel exposed via cgwindow; status menu item 剪贴板历史 discoverable (menu stays open; later suites tolerate it); storage=/tmp/quitenote-ui-smoke/ui-20261202-192852-9ebc9a40) |
| flash-notes | PASS | 717 | `` | screenshots/flash-notes-1796239743.png (main 520x640 panel exposed) |
| clipboard | PASS | 1824 | `` | screenshots/clipboard-1796239745.png (clipboard 760x520 panel exposed) |
| launcher | PASS | 3312 | `` | screenshots/launcher-1796239748.png (launcher panel exposed) |
| settings | PASS | 8311 | `` | screenshots/settings-1796239756.png (settings overlay visible in 520x640 panel, tab bar AX-reachable, clipboard tab switch verified by content markers, closed; open-frame=screenshots/settings-open-1796239755.png (dismissed quick panels first: launcher/clipboard panels)) |
| devcore | PASS | 683 | `` | screenshots/devcore-1796239757.png (DevCore storage isolation available) |
| screenshot-toolbar | PASS | 37714 | `` | screenshots/screenshot-toolbar-1796239795.png (toolbar ok: 右缘换工具高亮 874→640（贴边让位 -233pt）、居中换工具高亮 370→370 未横跳；录制钮 1332/1062 均屏内；frames=screenshot-toolbar-frame-stage1_default-1796239765.png,screenshot-toolbar-frame-stage2_widened-1796239771.png,screenshot-toolbar-frame-stage3_mid_default-1796239784.png,screenshot-toolbar-frame-stage4_mid_text-1796239790.png) |
| cleanup | PASS | 798 | `` | screenshots/cleanup-1796239795.png (production pids: none) |
