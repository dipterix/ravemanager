"""Stage app of the RAVE installer build for Windows: roots/app, the program that shows RAVE's
launcher in a window of its own (installer/windows/README.md, "The window").

  RAVE-launcher.exe         compiled from installer/windows/app by the C# compiler that is a part
                            of Windows, with RAVE's icon and the build id as its version
  RAVE-launcher.exe.config  tells .NET, which is a part of Windows too, where the DLLs are
  ExternBin/webview2        three DLLs of Microsoft's WebView2, which show a page with the web view
                            of the Microsoft Edge that is on the computer, and their license

Downloads the pinned version of WebView2 from nuget.org and checks its SHA-256; Microsoft must
have signed each DLL. Records WebView2Version and WebView2SHA256 in state/app.dcf."""

import os
import shutil
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (compile_window, download, fail, folder_size, pin, remove_tree, say, signer, step,  # noqa: E402
                     unzip, write_state)

build = step()
version = pin(build, "WebView2Version")
name = f"microsoft.web.webview2.{version}.nupkg"
sha = download(f"https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/{version}/{name}",
               build.downloads / name, pin(build, "WebView2SHA256"))
work = build.tmp / "webview2"
unzip(build.downloads / name, work)
root = build.roots / "app"
remove_tree(root)
webview2 = root / "ExternBin" / "webview2"
webview2.mkdir(parents=True)
for file in ("lib/net462/Microsoft.Web.WebView2.Core.dll", "lib/net462/Microsoft.Web.WebView2.WinForms.dll",
             "runtimes/win-x64/native/WebView2Loader.dll", "LICENSE.txt"):
    if not (work / file).is_file():
        fail(f"{name} has no {file}.")
    if file.endswith(".dll") and signer(work / file) != "Microsoft Corporation":
        fail(f"{file} of {name} should have Microsoft's signature, but is signed by: {signer(work / file) or 'nobody'}")
    shutil.copy2(work / file, webview2)
program = compile_window(build, root)
say("Compiled", program)
write_state(build.dir, "app", WebView2Version=version, WebView2SHA256=sha)
remove_tree(work)
say(f"roots/app: {folder_size(root)}")
