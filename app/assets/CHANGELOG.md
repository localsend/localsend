## 1.19.2 (2026-12-14)

macOS only update.

- fix(macos): items shared through the share extension sometimes never arrived in the app (@Tienisto)
- fix(macos): keep files, links and text received while the app is starting (@Tienisto)
- refactor(macos): remove the app group; the share extension now hands items over through a file (@Tienisto)

## 1.19.1 (2026-12-11)

- feat: show a banner in the receive tab instead of a popup for what's new after an update (@Tienisto)
- feat(android): draw a focus ring around the focused control on TV (@Tienisto)
- security: verify the saved fingerprint when sending to a favorite device (@Tienisto)
- security: limit the size of JSON request bodies to prevent memory exhaustion (@Tienisto)
- perf: stop the rotating logo animation when idle, covered or in background (@juanjomurillo12)
- fix: show loading indicator while importing a large file selection from "Send to" or launch arguments (@zhangkom)
- fix: keep multicast discovery working on old kernels without `SO_REUSEPORT` (@k6G52m4Dz75W)
- fix: remove dead Ko-fi donate button (@Bittu-the-coder)
- fix(cli): remove the file of an upload that did not complete (@imeerkhurram)
- fix(android): navigation fixes for TV (@Tienisto)
- fix(linux): drag and drop from Dolphin and other portal-based file managers adds no files (@mehmetbahadirgungor)

## 1.19.0 (2026-11-24)

- feat: add hashtag codes again for connecting to devices (@Tienisto)
- feat: show inbound/outbound reachability per device to help diagnose firewall issues (@Tienisto)
- feat: show an HTTPS badge in the device list tile when encryption is enabled (@Tienisto)
- feat: format timestamps using system date and time settings (@ShlomoCode)
- feat: group the changelog by release and type, and show what's new after an update (@ShlomoCode)
- feat(desktop): add an option to keep the LocalSend window above other windows (@ShlomoCode)
- feat: add keyboard shortcuts to accept or decline incoming transfers (@Tienisto)
- feat: add a Cancel button to the device name dialog (@ShlomoCode)
- feat(macos): use native window restoration to keep partially off-screen windows near their saved position (@ShlomoCode)
- feat(linux): add software rendering toggle with automatic fallback after a rendering crash (@Tienisto)
- feat(linux): add x86_64 rpm package to release workflow (@basil)
- feat(linux): support delta updates for the AppImage (@ShlomoCode)
- feat: add a copy button to the log screens (@ShlomoCode)
- feat(cli)!: replace `--file` with the `send` command for sending files and directories (@otanim)
- feat(cli): send text using --text, including input from stdin (@Tienisto)
- feat(cli): add builds for Alpine Linux (@julianxhokaxhiu)
- feat: make sending checksums opt-in (@Tienisto)
- security: prevent senders without a client certificate from impersonating favorite devices while sharing via link (@Tienisto)
- security: limit simultaneous incoming connections to prevent resource exhaustion (@Tienisto)
- security(cli): sanitize remote text before displaying it in the terminal (@Tienisto)
- perf: reduce memory use during file transfers (@luojiyin1987)
- fix: limit connection setup for pinned HTTP clients to 5 seconds (@Tienisto)
- fix: rank link-local IPv6 channels after IPv4 when choosing an address to dial (@Tienisto)
- fix: let cancellation interrupt reading prepare-upload and upload responses (@Tienisto)
- fix: stop a send session that was cancelled while prepare-upload was answering (@Tienisto)
- fix: avoid directory name collisions when receiving files (@ShlomoCode)
- fix(android): keep file names when saving to a custom folder (@Tienisto)
- fix(android): allow receiving files with the same name after moving them to Trash (@ShlomoCode)
- fix(ios): send shared links as text instead of two TXT files (@ShlomoCode)
- fix(macos): file sharing via Share Extension doesn't work in DMG builds (@ShlomoCode, @vdmkotai)
- fix(android): can't open files with unrecognized extensions (@ShlomoCode)
- fix(android): preserve file modification times when saving media to the gallery (@ShlomoCode)
- fix: show the actual save location path for receiving files (@ShlomoCode)
- fix: bound inline text previews to prevent large-message freezes (@kneeyard126)
- fix: show the real error when a file cannot be read while sending, instead of transferring it as an empty file (@leopalmieri-spec)
- fix: prevent a startup crash with legacy Quick Save settings (@ShlomoCode)
- fix(windows): fix LocalSend not opening after installation via WinGet (@ShlomoCode)
- fix(macos): prevent intermittent MissingPluginException during startup (@ShlomoCode)
- fix: release wakelock when a transfer fails (@bunnysayzz)
- fix: preserve the extension case and leading dot when numbering duplicate file names (@lingyicute)
- fix: pressing Enter now confirms file renaming (@ShlomoCode)
- fix: avoid adding a trailing dot when renaming files without an extension (@ShlomoCode)
- fix: apply zero-padding when numbering renamed files (@A-M-D-R-3-W)
- fix: keep device name unchanged when cancelling the dialog (@ShlomoCode)
- fix: close favorite editor after confirming changes (@ShlomoCode)
- fix: allow scrolling in the edit favorites dialog (@samdelong)
- fix: validate the port when adding or editing a favorite device (@ShlomoCode)
- fix: keep the message input dialog usable with large text and an open keyboard (@ArtemChikolaev)
- fix: accept PINs containing special characters (@ShlomoCode)
- fix: strip request URLs from HTTP client errors so the PIN is not exposed (@Tienisto)
- fix(android): use the phone's configured name or model when selecting "Use system name" in settings (@ShlomoCode)
- fix(mobile): prevent incomplete cache cleanup (@ShlomoCode)
- fix(macos): make Command+W close the window reliably (@ShlomoCode)
- fix(windows): show the LocalSend icon in the Share Sheet and "Share with" menu (@ShlomoCode)
- fix(windows): close the running app and remove autostart, the Send to shortcut and firewall rules on uninstall (@Tienisto)
- fix(ios): show LocalSend in the share menu on iOS 14 and 15 (@ShlomoCode)
- fix: normalize filenames to NFC so Korean jamo display correctly on Windows (@GhagSagar23)
- fix(android): avoid display flashes when opening or closing the app on some Android TVs (@ShlomoCode)
- fix(linux): prevent .deb startup failure when legacy AppIndicator is installed (@Tienisto)
- fix(linux): load bundled Rust library relative to the executable (@ShlomoCode)
- fix(linux): add EGL and GLES dependencies to deb package (@ShlomoCode)
- fix(linux): Flatpak drag-and-drop for files outside Downloads (@loucass)
- fix(linux): keep keyboard shortcuts working when Num Lock is enabled (@ShlomoCode)
- fix(linux): tray icon fails to load in Snap installations (@vicajilau)
- fix(linux): restore the dock icon for deb installations (@vicajilau)
- fix(linux): show the AppImage icon in the GNOME dash (@ShlomoCode)
- fix(linux): wrong window icon in deb installations on KDE Wayland (@Tienisto)
- fix(linux): name rpm desktop file after the application id so KWin shows the app icon (@Tienisto)
- fix(linux): install rpm icon without setuid, set StartupWMClass and require libappindicator-gtk3 (@Tienisto)
- fix(linux): show "LocalSend" as title in the system tray (@Josephur)
- fix(linux): match the native title bar to the app theme (@ShlomoCode)
- fix(linux): respect `XDG_CONFIG_HOME`, safely remove the desktop entry, and set its icon (@vicajilau)
- fix(linux): require glibc 2.34 when installing the DEB package (@ShlomoCode)
- fix(linux): don't show the farewell message during deb upgrades or reinstalls (@ShlomoCode)
- fix(windows): correct the MSIX helper architecture in ARM64 builds (@Tienisto)
- fix(windows): sign the embedded uninstaller as well as the installer (@Tienisto)
- fix: hide unsupported troubleshooting options (@ShlomoCode)
- fix(android): show an error when loading the installed apps list fails (@ShlomoCode)
- fix: show an error when web share translations fail to load (@ShlomoCode)
- fix(desktop): respect custom error-403.html even when web sharing is disabled (@Tienisto)
- fix(cli): cancel pending web shortcuts when pressing non-character keys (@ShlomoCode)
- fix: avoid division by zero on the progress page when a file fails in the millisecond the session starts (@Tienisto)
- i18n: add Kyrgyz (@nidara-duo)

## 1.18.2 (2026-08-21)

- feat: drag and drop files into the "Receive via link" browser page
- feat(desktop): allow customizing the web share pages by placing HTML files in a `web` folder next to the executable
- feat(cli): add version info to the Windows executable
- feat(linux): set actual version in the AppImage
- security: do not follow HTTP redirects sent by peers
- perf: improve file transfer throughput and reduce response delays
- fix: avoid startup failure in portable mode when the working directory is inaccessible (@Shlomo116)
- fix: use the standard port 3478 for the default STUN server
- fix: restore compatibility with 1.17.0 and earlier versions on missing multicast networks
- fix: devices running 1.17.0 and earlier could not add 1.18.0+ device as favorite
- fix: ignore proxies, fixes "TLS info not found" when a system proxy (e.g. Shadowrocket) is enabled
- fix: automatically restart the HTTP / multicast server when it dies or when the app resumes
- fix: drag and drop with a mix of folders and files
- fix: during transfer, add bottom padding when Advanced is open (@Chethan616)
- fix: do not crash at startup when the executable path cannot be resolved (@Shlomo116)
- fix(android): ignore unknown or invalid file modification times when reading files
- i18n: add Armenian

## 1.18.1 (2026-08-11)

Android+iOS only hotfix update.

- fix: revert button icon sizes to 24
- fix: when sending a message that is accepted immediately, a ghost device list tile appears
- fix(mobile): when sending a link message, the "Open" button overflows
- fix(android): add missing ACCESS_LOCAL_NETWORK permission that is required for Android 17+
- i18n: add Belarusian (@pavel-miniutka), Irish (@aindriu80)

## 1.18.0 (2026-08-10)

- feat(cli): initial CLI release
- feat: receive via link
- feat: custom color theme via color picker
- feat: ipv6 support
- feat: checksum support (enabled by default)
- feat: automatically accept files by favorite devices by default
- feat: use decimal units for file sizes (1 GB = 1000 MB) to match macOS, iOS, Android, and Linux
- feat: enable starting text share via command line using `--text` or `-t` flags (@guilhermetiscoski)
- feat: improve remaining time formatting for long transfers (@ShlomoCode)
- feat: change duplicate file naming from "file-1.txt" to "file (1).txt" format (@kartoshka95)
- feat(android, ios, macos): respect system-wide animation preferences on first app startup (@nitheesh-daram)
- feat(android): run file transfer in background
- feat(android): add quick settings tile for instant app launch (@Voltra)
- feat(windows): add LocalSend to share sheet (@chenxdust)
- feat(macos): implement button to quickly open firewall settings from troubleshoot page (@ShlomoCode)
- feat(macos): add Command+Comma shortcut to open settings (@ShlomoCode)
- feat(macos): use user-friendly ComputerName instead of the technical hostname (@ShlomoCode)
- feat(macos): enable Dock icon text-drop even when the app is not running (@ShlomoCode)
- feat(linux): use native window decorations instead of large GTK3 headerbar (@nixigaj)
- perf: faster transfers for slow receiving devices
- fix: receiving / sending many files no longer freeze / lag
- fix: release wake lock after file transfer completes to allow device sleep (@kartoshka95)
- fix: text message content displayed three times in history dialog (@ew-sirenko)
- fix: text message content size calculation (@ew-sirenko)
- fix: save DNG files to image gallery (@ShlomoCode)
- fix(ios, android): prevent transfer error by saving unsupported media formats to folder instead of gallery (@ShlomoCode)
- fix(android): share to LocalSend sometimes doesn't work
- fix(android): preserve location metadata when sharing media (@ShlomoCode)
- fix(macos): prevent Dock icon from briefly appearing during autostart when "Start hidden" is enabled (@ShlomoCode)
- fix(macos): Dock icon drag-and-drop and Share Extension working again (@ShlomoCode)
- fix(linux): add CJK font support for Chinese, Japanese, and Korean text (@Mr-Ebonycat)

## 1.17.0 (2025-02-19)

- feat: add advanced setting to filter network interfaces (@Tienisto)
- feat(mobile): swipe gesture to select multiple media files (@Tienisto)
- feat(windows): when pasting an image, automatically convert it to PNG (@BrianMwit)
- feat(android): add option to open gallery when image/video was automatically saved (@Tienisto)
- fix: path traversal vulnerability when saving files (@Tienisto)
- fix: black screen when tapping on "Back" twice in "Share via link" (@Tienisto)
- fix(macos): window disappears on command key when minimize to tray is enabled (@Tienisto)
- fix(windows): do not poll local IP resulting in unwanted location permissions (@Tienisto)

## 1.16.2 (2024-11-06)

- fix(ios): share from other apps to LocalSend doesn't work in iOS 18 (@Tienisto)

## 1.16.1 (2024-11-05)

- feat: show exact error message when using IP address dialog or favorite dialog (@Tienisto)
- feat(desktop): highlight file when tapping "Show in folder" (@Tienisto)
- fix(android): properly close app on back gesture (@Tienisto)

## 1.16.0 (2024-11-03)

- feat: improve transfer speed if the sending device is the bottleneck by using Rust as HTTP client and multithreading (@Tienisto)
- feat: add option to automatically receive files only from favorites (@Davte)
- feat: only automatically finish when files are either successfully received or skipped (@Tienisto)
- feat: improve various padding and spacing issues in RTL languages (@ShlomoCode)
- feat: persist "advanced settings" toggle (@Nolle10)
- feat: add alias-regeneration button and alias update dialog (@Nolle10)
- feat(macos): drag-and-drop files and text into menu bar icon (@ShlomoCode)
- feat(macos): drag-and-drop text into the app icon (@ShlomoCode)
- feat(macos): include LocalSend as a share target in the share menu (@ShlomoCode)
- feat(macos): starts hidden in menu bar instead of being minimized when autostart is enabled (@ShlomoCode)
- feat(macos): show error and success state in the app icon (@ShlomoCode, @Tienisto)
- feat(macos): also have autostart option in sandboxed version (App Store) (@ShlomoCode)
- feat(macos): LocalSend installed via dmg installer is sandboxed (@Tienisto)
- feat(android): enable clipboard button (@Seidko)
- feat(ios): enable clipboard button (@AnessZurba)
- fix(macos): reopen app from launchpad after minimizing to menu bar should make window visible (@ShlomoCode)
- fix(macos): persist write access to download location after app restart (@ShlomoCode)
- i18n: add Malaysian (@Gloridust), Slovak (@dodog)

## 1.15.4 (2024-08-20)

- feat: add button to retry a failed file transfer (@Tienisto)
- feat: show tooltip on the "Scan" button (@Tienisto)
- feat: treat any URI as link, so it becomes clickable on receiver (e.g. file://, obsidian://) (@Tienisto)
- feat(mobile): adjust button width in send tab to indicate that it's scrollable (@Tienisto)
- feat(windows): title bar color should match the system theme (@FutoTan)
- fix: memory leak when sending files (regression in 1.15.0, 1.15.2 only fixed receiving files) (@Tienisto)
- fix(windows): LocalSend window is invisible at app start (@Tienisto)
- i18n: distinguish between "Exit" and "Quit" depending on the platform (@sergd88)
- i18n: add Hindi (@rishi-singh26)

## 1.15.3 (2024-07-29)

- feat: reduce receive history length to 30 items to increase performance (@Tienisto)
- feat: show error message when initialization fails for better debugging (@Tienisto)
- fix(android): properly close app on back gesture (@Tienisto)

## 1.15.2 (2024-07-25)

- feat: extract network scanning to separate threads, scanning should not cause UI lags anymore (@Tienisto)
- feat(windows): use bigger icon for the installer (@Tienisto)
- fix: memory leak when receiving files, properly receive files that exceed available RAM (@Tienisto)
- fix(android): save files outside of Download folder (@Tienisto)
- fix(windows): use correct portable settings file when started via autostart (@Tienisto)
- fix(windows): make installer work on arm64 (@Tienisto)

## 1.15.1 (2024-07-18)

- feat: support Internet Explorer 8 (IE8) in web share (@Tienisto)
- feat: save auto accept state when switching encryption mode in web share (@Tienisto)
- feat: switch to "Send" tab when pasting via keyboard shortcut (@Tienisto)
- fix: count PIN tries correctly in web share (@Tienisto)
- fix(android): crash when picking files or folders on Android TV (@Tienisto)
- fix(windows): crash when sum of file sizes is greater than 2 GB (@Tienisto)
- fix(windows): bundle required DLL files to avoid crash on app start (@Tienisto)
- fix(macos): hide autostart option when installed via App Store because this switch is not working (@Tienisto)

## 1.15.0 (2024-07-15)

- feat: add clear button in the send tab (@Caesarovich)
- feat: save text messages to history (@Tienisto)
- feat: keep timestamps of transferred files (@Tienisto)
- feat: add option to require PIN when sharing via link (@Tienisto)
- feat: add option to require PIN when receiving files (@Tienisto)
- feat: add option to open parent folder of received files in history (@Tienisto)
- feat: confirm before adding or removing favorites in the nearby devices list (@Tienisto)
- feat: add URL view when sharing via link that shows the URL in bigger font (@harriseldon)
- feat: add discovery timeout setting for advanced users (@o2e)
- feat(android): do not require MANAGE_EXTERNAL_STORAGE, implement Android SAF (@Tienisto)
- feat(android): do not copy files to cache when select via file picker (@Tienisto)
- feat(windows): add context menu integration ("Send to") (@Tienisto)
- feat(windows): toggle "start hidden" in-app instead of referring to the system settings (@Tienisto)
- feat(desktop): make auto start + start hidden more stable, now listens to `--hidden` parameter instead of `autostart` (@Tienisto)
- feat(desktop): load initial files from command line arguments (@Tienisto)
- feat(desktop): show progress in the taskbar (@NightFeather0615)
- feat(macos): handle files that were dropped into the app icon (@Tienisto)
- fix: sanitize file names with invalid characters (@Caesarovich)
- fix: UI overflow when window height is too small (@CHUNG-HAO)
- fix(ios): make documents files visible to the Finder / AppleDevices app (@twinkles-twinstar)
- fix(windows): correctly remove tray icon when closing the app (@zpp0196)
- fix(windows): don't keep file open (@NightFeather0615)
- fix(linux): compatibility with newer libayatana versions (@ix5)
- i18n: add Serbian (@nebojsatomic), Finnish (@jooapa), Romanian (@UnifeGi)

## 1.14.0 (2024-02-26)

- feat: add option to automatically accept requests when sharing via link (@MisterChangRay, @Tienisto)
- feat: use fix button width for all buttons in the selection row (only noticeable in Russian) (@Tienisto)
- fix: picking many files should not freeze the UI (@Tienisto)
- fix: do not create a new session for the same IP when sharing via link (@MisterChangRay)
- fix(android): save files to SD card on Android 10 or older (@Tienisto)
- i18n: add Danish (@Limfjorden)

## 1.13.1 (2023-12-08)

- feat: add a short delay when "Auto Finish" is enabled (@Tienisto)
- feat: automatically update the device name of favorite devices when they were unchanged by the user (@Tienisto)
- feat: expand file picker buttons if the button text is too long (@Tienisto)
- fix: various crash issues by downgrading Flutter from 3.16 to 3.13 (@Tienisto)

## 1.13.0 (2023-12-04)

- feat: add option to automatically finish after successful transfer (@Tienisto)
- feat: show favorite name in the device list if marked as favorite (@Tienisto)
- feat: ignore duplicate files when selected from file picker (@programmermager)
- feat: add donation options (@Tienisto)
- feat: add Yaru theme (@Tienisto)
- feat(desktop): uses `settings.json` located next to the executable if available for portable mode (@Tienisto)
- feat(windows): make windows icon sharper (@Tienisto, @sergd88)
- feat(macos): add Command+W shortcut to close the window (@Q1CHENL)
- fix: also show an OLED color mode option when dynamic colors are not supported by OS (@dhruvanbhalara)
- fix: sync button should spin right away when clicked (@Tienisto)
- fix(android): request permission when saving files outside of downloads folder (@Tienisto)
- fix(ios): fix permission error when picking directory (@Tienisto)
- fix(ios): clear cache when file is shared from another app (@Tienisto)
- i18n: add Greek (@multipetros), Khmer (@nidexingg)

## 1.12.0 (2023-10-25)

- feat: add favorites (@Tienisto)
- feat: add OLED color mode (@Tienisto)
- feat: show dialog before clearing history (@pantshaswat, @Tienisto)
- feat: show clear button in apk picker search bar (@Tienisto)
- feat: use better colors for the toggle switches in the settings (@gitstart)
- feat: drastically improve GPU usage by optimizing the spin animation (@Tienisto)
- feat(desktop): support pasting from clipboard (@gitstart, @Tienisto)
- feat(linux): allow disabling client side decorations on Wayland (@I-Want-ToBelieve)
- feat(android): use high framerate on devices that lock at 60 Hz like on some OnePlus phones (@Tienisto)
- fix(desktop): fallback to "$HOME/Downloads" when default downloads folder is unavailable (@Sqbika)
- i18n: add Vietnamese (@faea726), Thai (@watchakorn-18k), Basque (@xezpeleta)

## 1.11.1 (2023-09-04)

- feat: hide color setting when dynamic colors are not supported (@Tienisto)
- feat(linux): use white icon for the linux tray (@GaryElshaw, @Tienisto)
- fix: possible race condition leading to zero total files (@Tienisto)
- fix(android): navigation bar color on Android 9 and earlier (@Tienisto)
- fix(android): add `requestLegacyExternalStorage` again (that was removed in 1.11.0) (@Tienisto)
- fix(linux): do not use zenity dependency anymore for file picker (@Tienisto)

## 1.11.0 (2023-08-28)

- feat: optionally enable HTTPS (encryption) when share via link (@Tienisto)
- feat: use switches instead of dropdowns for settings (@forecaster-cyber)
- feat: tapping on scan button clears found devices (@Tienisto)
- feat: text message dialog is multiline only (@Tienisto)
- feat: add option to disable animations (@Tienisto)
- feat: add option to not save to history (@Tienisto)
- feat: add option to customize device model (@Tienisto)
- feat(desktop): bind "ESC" key to go to the previous page (@RiverTwilight, @Tienisto)
- feat(android, ios): open link in new browser tab (@Tienisto)
- feat(linux): enable autostart feature (@TheGB0077)
- fix(android, ios): Save GIFs and image metadata (@natsuk4ze)
- fix(android, ios): handle decline permission when picking files (@Tienisto)
- fix(desktop): GPU usage when hidden to tray (@Tienisto)

## 1.10.0 (2023-06-02)

- feat: dynamic colors (Material You) (@Tienisto)
- feat(android): sharing APKs includes version in file name (@Tienisto)
- feat(windows): restore Windows 7 support (@Tienisto)
- feat(windows): use specialized fonts for Chinese, Japanese and Korean (@graphemecluster, @Tienisto)
- fix: cancellation fixes during active file transfer (@SelaseKay)
- fix(windows): possible settings corruption (@TheGB0077, @Tienisto)
- fix(android): get downloads directory correctly (@Tienisto)
- fix(ios): could not save HEIC files (@Tienisto)

## 1.9.1 (2023-05-05)

- feat: add folder should include the folder itself
- fix: handle file names with special characters in link share mode
- fix(android): fix status bar icon color after picking a media file
- fix(linux): add libayatana-appindicator3-1 to AppImage dependencies (by @TheGB0077)

## 1.9.0 (2023-04-23)

- feat: directory share
- feat: share via browser link (for non-LocalSend users)
- feat: add "delete from history" button when file could not be opened (by @TheGB0077)
- feat: close message request when copied / opened link
- feat: slightly improve transfer speed
- feat: implement LocalSend protocol v2 with v1 fallback
- feat: scan (sync) button automatically scans all network interfaces when count < 3
- feat(android, ios): add "Save to gallery" setting button in file receive options
- feat(desktop): move troubleshoot out of navigation into send page
- feat(desktop): save last window position (by @TheGB0077)
- feat(android): enable edge-to-edge mode
- feat(android): add monochrome app icons for Android 13 (by @h9419)
- feat(android): set custom download path
- feat(linux): enable system tray (by @TheGB0077)
- fix: in multi-recipient mode, retrying causes a "canceled by sender" on the recipient device
- fix: clear selection after finished message transfer
- fix(ios): could not scan local network on iOS 14+ (by @TheGB0077)
- fix(android, ios): fallback asset picker strings to English translation (by @TheGB0077)
- fix(linux): header bar glitches
- i18n: add fa

## 1.8.0 (2023-03-05)

- feat: add send modes (single recipient, multiple recipients)
- feat: selection gets cleared after finish by default (part of send modes feature)
- feat: share to multiple recipients in parallel
- feat: add troubleshoot page
- feat: add 2 buttons to receive history: open folder + delete history
- feat: cleanup scan UI by hiding multiple network interfaces inside the scan button
- feat: edit text message in selected files
- feat: improve device discovery by answering with TCP instead of UDP
- feat(ex. iOS): pressing destination directory in progress page will open the directory
- feat(android): share apk and install apk
- feat(android): Android TV support
- feat(android): show loading indicator when picking (large) files
- feat(windows): left click on tray icon opens app
- feat(linux): add Control+Q shortcut to exit app
- fix: handshake error in unencrypted mode
- fix: also scan multicast when pressing on a subnet sync button
- fix(android): missing app icon on Android 7
- fix(android,ios): show error message when saving to gallery failed
- i18n: add bn, nl, uk

## 1.7.0 (2023-02-11)

- feat: improve device discovery by enabling multicast
- feat: received files history
- feat: show recent IP addresses in manual IP input
- feat: separate language settings page
- feat: message input is horizontally scrollable when multiline is unselected
- feat: open message normally in QuickSave mode (instead of saving it into a file)
- feat: improve error handling and add possibility to show exact error message for debugging
- feat: add unencrypted HTTP mode (for debugging)
- feat(android): keep file name when saving to photos
- feat(desktop): use bigger default window size if display is big enough
- feat(windows): use "Microsoft YaHei UI" font in Windows which works better with Chinese characters
- fix: cache cleanup on iOS
- i18n: add ar, es-ES, fr-FR, hu, in, it, iw, ja, ko, ne, pl, pt-BR, ru, sv, tr, zh-Hant-HK, zh-Hant-TW (Thanks to all the contributors!)

## 1.6.2 (2023-01-28)

- fix(desktop): close current instance when another is already open
- fix: cannot receive files when Chinese language is active
- fix(android, ios): share files with non-English names

## 1.6.1 (2023-01-27)

- fix(windows): app crashes when minimized to tray
- fix(android, ios): share intent sometimes not working
- fix(android, ios): scan not triggered when coming from share intent
- fix(android, ios): share intent produced duplicates after finishing a transfer

## 1.6.0 (2023-01-27)

- feat: show thumbnail in progress page
- feat: improve cache clearing mechanism
- feat: hashtag input now tries all combinations when multiple subnets are given
- feat(desktop): show dialog instead of bottom sheet when adding files
- feat(windows, mac): minimize to tray
- feat(windows): launch on login
- feat: add multiline toggle to message input
- fix: show correct file count in progress page
- fix: add self-discovering prevention
- i18n: add Simplified Chinese

## 1.5.2 (2023-01-14)

- F-Droid Release

## 1.5.1 (2023-01-10)

- fix(windows): app sometimes crash on start

## 1.5.0 (2023-01-09)

- feat: quick save mode
- feat: accept requests partially
- feat: set destination directory during accept phase
- feat: rename incoming files
- feat: keep screen on during file transfer
- feat: tap to open selected file before sending

## 1.4.0 (2023-01-06)

- feat: support multiple local IP addresses
- feat: detect if message is a link and add a button to open the link

## 1.3.1 (2023-01-03)

- fix: local IP sometimes not found

## 1.3.0 (2023-01-03)

- feat: enter custom target address
- feat: tap to open received file
- feat: responsive UI
- feat(ios): receive share intent
- feat(windows): set destination folder
- fix: update nearby device attributes when scan again

## 1.2.0 (2022-12-31)

- feat: drag and drop files
- feat: share plain messages
- feat(android): receive share intent

## 1.1.0 (2022-12-30)

- feat(android): add media picker
- feat(ios): merge image and video to common media picker
- fix(android): missing internet permission

## 1.0.0 (2022-12-29)

- Initial Release
