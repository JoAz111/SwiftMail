on run argv
    if (count of argv) is not 1 then error "Expected the unique layout volume name"
    set layoutVolumeName to item 1 of argv

    tell application "Finder"
        set targetDisk to disk layoutVolumeName
        tell targetDisk
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set the bounds of container window to {100, 100, 740, 500}
            set viewOptions to icon view options of container window
            set arrangement of viewOptions to not arranged
            set icon size of viewOptions to 128
            set text size of viewOptions to 15
            set background color of viewOptions to {64250, 64250, 64250}

            set position of item "SwiftMail.app" to {180, 230}
            set position of item "Applications" to {460, 230}
            update without registering applications
            delay 1
            close
            open
            delay 1
            close
        end tell
    end tell
end run
