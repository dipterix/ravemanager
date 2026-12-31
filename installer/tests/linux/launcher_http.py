"""Requests to launcher 2, as its page in a browser makes them, for test-service.R; Python's
standard library only.

    launcher_http.py get <url>
    launcher_http.py post <url> <path> [<name>=<value>...]

get prints the HTTP status of a GET of <url>, after redirects; 0 when nothing answers.
post first opens the page <url>apps/, which gives the launcher's CSRF cookie and the token
in the page, then sends the form fields to <url><path> with that token, as the page's
own requests do. It prints the HTTP status, and the answer's text on the lines after it.
No proxy is used, whatever the environment says.
"""

import http.cookiejar
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

TOKEN = re.compile(r'<meta name="csrf-token" content="([^"]+)"')


def fetch(browser, request):
    """The status and the text of the answer to `request`; 0 and "" when nothing
    answers."""
    try:
        with browser.open(request, timeout=30) as answer:
            return answer.status, answer.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode("utf-8", "replace")
    except OSError:
        return 0, ""


def main(words):
    command, url = words[0], words[1]
    browser = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                          urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    if command == "get":
        print(fetch(browser, url)[0])
        return
    status, page = fetch(browser, urllib.parse.urljoin(url, "apps/"))
    token = TOKEN.search(page)
    if status != 200 or token is None:
        print(status)
        print("The page apps/ gave no CSRF token.")
        return
    fields = dict(word.split("=", 1) for word in words[3:])
    request = urllib.request.Request(urllib.parse.urljoin(url, words[2]),
                                     data=urllib.parse.urlencode(fields).encode("utf-8"),
                                     headers={"X-CSRFToken": token.group(1)})
    status, text = fetch(browser, request)
    print(status)
    print(text)


main(sys.argv[1:])
