-- RAVE.app, a stay-open AppleScript applet (installer/macos/app/RAVE.applescript;
-- stage app of installer/macos/build.sh compiles it with osacompile -s).
--
-- Opening the app opens this account's RAVE in the default web browser,
-- starting RAVE first when it does not run. The app stays in the Dock while
-- RAVE runs; quitting the app stops RAVE. The helper
-- Contents/Resources/rave-app.sh does the work: it starts and stops RAVE and
-- keeps its log and process id in ~/Library/Logs/RAVE.
-- installer/macos/README.md ("The app") describes both.
--
-- The script keeps no properties or globals: an applet saves those back into
-- its own bundle, which would break the app's signature. The helper's files
-- hold the state instead.

-- Runs the helper. When the helper exits with a status other than 0, this
-- raises an error with that number, and with the helper's stderr as message.
on helper(command)
	set helperPath to POSIX path of (path to resource "rave-app.sh")
	return do shell script "/bin/bash " & quoted form of helperPath & " " & command
end helper

-- Opens a URL in the default web browser with /usr/bin/open, a separate
-- program, rather than with "open location": stage sign signs the app with
-- the hardened runtime (which notarization requires) and no entitlements, so
-- opening the browser should not depend on what the runtime lets the applet
-- itself do.
on openURL(theURL)
	do shell script "/usr/bin/open " & quoted form of theURL
end openURL

-- The URL once RAVE answers, or "" while it is still starting (status 2)
on waitOnce()
	try
		set answer to helper("wait")
	on error errorText number errorNumber
		if errorNumber is 2 then return ""
		error errorText number errorNumber
	end try
	return text 7 thru -1 of answer
end waitOnce

on startRAVE()
	set answer to helper("open")
	if answer starts with "running " then
		openURL(text 9 thru -1 of answer)
		return
	end if

	set progress description to "Starting RAVE"
	set progress additional description to "RAVE opens in your web browser when it is ready."
	set progress total steps to 180
	set progress completed steps to 0
	set raveURL to ""
	repeat with i from 1 to 180
		set raveURL to waitOnce()
		if raveURL is not "" then exit repeat
		set progress completed steps to i
		delay 1
	end repeat
	if raveURL is "" then
		error "RAVE did not answer within 3 minutes. Its log is ~/Library/Logs/RAVE/rave.log."
	end if

	set warningText to helper("warnings")
	if warningText is not "" then
		display dialog warningText with title "RAVE started with warnings" buttons {"OK"} default button "OK" with icon caution
	end if
	openURL(raveURL)
end startRAVE

on run
	try
		startRAVE()
	on error errorText number errorNumber
		-- -128: the user stopped the start in the progress window
		if errorNumber is not -128 then
			display alert "RAVE could not start" message errorText as critical
		end if
		quit
	end try
end run

-- The Dock icon was clicked, or the app opened again
on reopen
	try
		openURL(helper("url"))
	end try
end reopen

-- RAVE stopped by itself (it crashed, or was stopped from Terminal): quit too
on idle
	try
		helper("url")
	on error
		quit
	end try
	return 10
end idle

on quit
	try
		helper("stop")
	end try
	continue quit
end quit
