# The RAVE remote API, version 1

The RAVE launcher can act as a RAVE server: the server user turns it on on the Remote
Connection page, on one IP address of the computer, and adds users. A user's computer
then lists, starts and stops RAVE sessions on the server, with `rave remote ...` in
Terminal or from the cards of the launcher's Apps page. Both call this API.

This file is for whoever writes another server or another client (a server on Windows or
Linux, for example), or debugs this one. The server is in
`inst/launcher/R/remote-server.R`; the client's requests are in `R/remote-http.R`, the
keys and signatures in `R/remote-crypto.R`, and the commands in `R/remote-commands.R`.

The API is plain HTTP, meant for an intranet. Requests and replies are signed, not
encrypted: anyone on the network path can read them but cannot forge them, nor send a
request again while the server runs (it refuses a nonce it took in the last 10 minutes,
and a time more than 5 minutes off its clock). It remembers the nonces in memory only,
though: after it starts again (turned off and on, or the launcher restarted), a request
signed less than 5 minutes earlier is taken once more.

## Conventions

- Base URL: `http://<ip>:<port>/api/v1/`. The port is 17282 unless the server user chose
  another one (1024 to 65535).
- Bodies are JSON in UTF-8, at most 65536 bytes. A request without a body sends none, and
  an empty body counts as the empty object `{}`.
- Times are ISO 8601 in UTC (`2026-12-16T00:00:00Z`); the time of a request is in seconds
  since 1970.
- Ids are opaque. A job id looks like `job-261216-093102-K7QZ`, a session id like
  `session-261216-093102-EST-4F2A`, but a client must not read anything into them.
- No request or reply carries a path of the server's files.
- A user is `<group>:<name>`, such as `lab-a:alice`. A user added without a group is in
  `(no-group)`: `(no-group):bob`.

## Keys

Every key is an X25519 key (RFC 7748).

- **U, the user key.** The server makes it when its user adds a user (`rave host user
  add`, or Add user on the page), and keeps its private half. Its public half is the key
  the server user gives the user, as text: `rave-key-1:` followed by the base64 of its 32
  bytes. A client ignores spaces and line breaks in it (a mail or a chat may add them).
- **C, the client key.** The client makes it for the handshake and keeps its private
  half. Its public half travels once, in the handshake.
- **The fingerprint** of a key, which both sides show to compare by eye, is the first 16
  hex digits of the SHA-256 of its 32 bytes, in four groups of four: `f35e-5616-160a-30bf`.

Both sides compute the same 32 bytes Z = X25519(C private, U public) = X25519(U private,
C public), and derive two keys from it with HKDF-SHA256 (RFC 5869, on HMAC-SHA256, 32
bytes of output):

- `K_pair = HKDF(Z, salt "rave-pair-1", info "<ip>\n<user>\n<C public, base64>")` signs
  the handshake and its reply;
- `K_user = HKDF(Z, salt "rave-request-1", info "<ip>\n<user>")` signs every later request
  and reply.

`<ip>` is the server's address as the user was bound to it (the address the server
listens on), and `\n` a line feed. Neither the key the server user gives nor any private
key ever travels. Since the address is in each key and in each signed text, a user works
only at that address, on any port.

## Signing a request

The text a request signs has eight lines, joined by line feeds, with no line feed at the
end:

```
RAVE-API-1
<method, in capitals>
<path, such as /api/v1/jobs>
<query, without its leading "?"; an empty line when there is none>
<the server's ip>
<time: seconds since 1970, a whole number>
<nonce: base64 of 16 random bytes, new for each request>
<hex SHA-256 of the body; that of no bytes when there is no body>
```

The MAC is the base64 of HMAC-SHA256 of that text, with `K_user`. The request sends it in
its Authorization header, each value in double quotes:

```
Authorization: RAVE-HMAC-SHA256 user="<group>:<name>", time="<time>", nonce="<nonce>", mac="<mac>"
```

The handshake is signed with `K_pair` instead, and brings the client's public key:

```
Authorization: RAVE-PAIR user="<group>:<name>", key="<C public, base64>", time="<time>", nonce="<nonce>", mac="<mac>"
```

A request with a body sends `Content-Type: application/json`.

## Signing a reply

Once the server knows the user and their key, it signs its reply, refusals included, in
the header `X-RAVE-MAC`: the base64 of HMAC-SHA256, with the request's key (`K_pair` for
the handshake, otherwise `K_user`), of

```
RAVE-API-1-REPLY
<the request's nonce>
<the reply's status, such as 200>
<hex SHA-256 of the reply's body>
```

The rules for a client:

- A success (2xx) counts only with a right `X-RAVE-MAC`. A success that does not carry
  one is an error: "The reply is not signed by the RAVE server at `<ip>:<port>`".
- A refusal the client cannot check (no `X-RAVE-MAC`, or a wrong one) is shown with
  "(unverified: ...)" after its message, and never acted on: the client never forgets a
  user, or changes anything else, because of one.

## What the server checks, in order

1. The Authorization header: its scheme (`RAVE-PAIR` for `POST /handshake`,
   `RAVE-HMAC-SHA256` for every other request) and the fields that scheme needs.
   Otherwise 401 `unauthorized`, unsigned.
2. The body: at most 65536 bytes, otherwise 400 `bad-request`.
3. The time: at most 300 s from the server's clock, otherwise 401 `clock`, whose error
   also has `server_time`.
4. The nonce: not one of a request it accepted in the last 600 s, otherwise 401 `replay`.
   The server keeps these nonces in memory only, and forgets them when it starts again.
5. The user: one bound to the address the server listens on, whose handshake is done (for
   the handshake, any user of that address whose key the server keeps). Otherwise 401
   `unknown-user`.
6. The MAC, otherwise 401 `bad-mac`.

From step 2 on, a refusal is signed when the server knows the user and their key.

## Errors

A refusal has a JSON body:

```json
{"error": {"code": "conflict", "message": "job-261216-093102-K7QZ is running."}}
```

`message` is a sentence to show as it is. Some errors have more fields: `items`, an array
of strings (a profile's problems), or `server_time`.

| Status | Code | When |
| --- | --- | --- |
| 400 | `bad-request` | A body that is too large, is not a JSON object, or has a job type or a port the server does not take |
| 401 | `unauthorized` | No Authorization header of the right scheme |
| 401 | `clock` | The request's time is more than 300 s off; `server_time` is the server's |
| 401 | `replay` | The nonce was used already |
| 401 | `unknown-user` | No such user at this address, or one whose handshake is not done |
| 401 | `bad-mac` | The MAC is wrong: the client's keys are not the ones the server made |
| 403 | `forbidden` | Starting or stopping another user's job |
| 404 | `not-found` | No such path, or a job the user does not see |
| 409 | `conflict` | A handshake done already, a job that is busy, a profile with problems (`items`), a port in use, or an address that is not the server's any more |
| 500 | `server-error` | The server failed; its `launcher.log` says why |
| 503 | `unavailable` | The server has no RAVE build to start sessions with |

## Endpoints

### `POST /api/v1/handshake`

The user's first request, signed with `K_pair` and with the `RAVE-PAIR` header, which
brings C's public key. The server keeps that key, with where the request came from and
when. The key the server user gave works once: a second handshake of the same user is 409
`conflict`, and the server user adds another user for another computer.

201, signed with `K_pair`:

```json
{
  "user": {"name": "alice", "group": "lab-a", "profile": "lab (User)"},
  "server": {"name": "lab-mac", "api": 1, "build": "2026.12.0", "capabilities": {"jobs": ["rave_session"]}}
}
```

`profile` names the profile the user's sessions start with as the launcher's pages name
it, never by its path. `build` is the server's RAVE build (null without one).
`capabilities.jobs` lists the job types the server runs.

### `GET /api/v1/me`

The same body as the handshake's, with 200: a check that the user still works.

### `DELETE /api/v1/me`

The user removes themselves, as `rave host user delete` removes them on the server: their
running jobs stop, their key and record go, and their jobs become the server user's
(their sessions stay on the server). 202:

```json
{"removed": "lab-a:alice", "stopping": ["job-261216-093102-K7QZ"]}
```

### `GET /api/v1/jobs`

The jobs the user sees, those still starting included. 200:

```json
{"jobs": [
  {
    "id": "job-261216-093102-K7QZ", "type": "rave_session",
    "meta": "session-261216-093102-EST-4F2A", "status": "running",
    "host": "10.0.0.5", "port": 8788, "url": "http://10.0.0.5:8788/",
    "created": "2026-12-16T15:31:02Z",
    "owner": {"user": "lab-a:alice", "you": true},
    "error": null
  }
]}
```

A job:

| Field | What it is |
| --- | --- |
| `id` | The job's id |
| `type` | `rave_session`, the only type today |
| `meta` | For `rave_session`, the session's id; null until the session is made |
| `status` | `starting`, `running`, `stopped` or `failed` |
| `host`, `port` | Where its session listens (the user's address); null when not known |
| `url` | While it runs, the address that opens it; otherwise null |
| `created` | When the job was made |
| `owner` | `user`, whose job it is, and `you`, whether that is the user who asks |
| `error` | Why its last start failed, or why the server stopped it; otherwise null |

### `POST /api/v1/jobs`

Starts a new job: a RAVE session with the profile of the user's group, listening on the
user's address only. The body:

```json
{"type": "rave_session", "port": null}
```

`type` may be left out (`rave_session`). `port` is null, left out or 0 for a random free
port, otherwise a whole number from 1024 to 65535. 202 with `{"job": <the job>}`, its
status `starting`. The session starts in the background: the client asks `GET /jobs`
until its job runs (the launcher asks every second, `rave remote ... job run` for up to
200 s), then opens its `url`.

Refusals: 400 for a body, type or port it does not take; 503 without a RAVE build; 409
for a profile with problems (in `items`) or a port in use.

### `POST /api/v1/jobs/{id}/start`

Starts the session of the user's own job again, on the address it was started at, with
the profile it was started with; a job whose first start failed before its session was
made gets a new session. The body is `{"port": null}` or a port, as above. 202 with
`{"job": <the job>}`.

Refusals: 404 for a job the user does not see; 403 for another user's job; 409 while it
runs or starts, when its session is gone from the server, or when its address is not one
of the server's any more.

### `POST /api/v1/jobs/{id}/stop`

Stops the user's own job, with the processes its session started. No body. 202:

```json
{"job": {"id": "job-261216-093102-K7QZ", "status": "stopping"}}
```

Refusals: 404, 403 as for start; 409 when it does not run.

A path outside `/api/v1/` is 404 `not-found`. Under it, every request but the handshake
is checked first (above), so an unknown method or path is 401 when the request is not
signed right, and 404 `not-found` (signed) when it is. `/api/v1/files` is reserved for
file transfer, and is 404 for now.

## Who sees and changes which jobs

- A user sees their own jobs and those of the other users of their group. A user of
  `(no-group)` sees only their own.
- Only the user who started a job starts or stops it.
- No user sees the server user's own sessions.
- Each group has one profile, which its users' new sessions start with; `(no-group)` has
  the server's default profile until the server user gives it one.
- A session listens on the user's address only (the server's IP the user is bound to),
  never on all of the server's interfaces.
- A RAVE session has no login of its own: anyone who can reach its address can open it.
  The API decides who can list, start and stop sessions, not who can open them.

## Test vectors

These values come from the functions in `R/remote-crypto.R` and `R/remote-http.R`, with
the X25519 keys of RFC 7748 section 6.1: Alice's as C, Bob's as U.

```
C private  77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a
C public   8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a
           base64: hSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=
U private  5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb
U public   de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f
           as the key to give: rave-key-1:3p7bfXt9wbTTW2HC7OQ1Nz+DQ8hbeGdNrfx+FG+IK08=
           fingerprint: f35e-5616-160a-30bf
Z          4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742
```

With the server at `10.0.0.5` and the user `lab-a:alice`:

```
K_pair     e483f7dd874d1786e29b384da778abab4f595cefce238d282266fa5556900bdc
K_user     b11bb812c802f3a4b58c3fcfa63cb2aa1232e60270de94133c835f7a5453e8f7
```

The handshake at time 1797379200 (2026-12-16T00:00:00Z), with the nonce
`AAECAwQFBgcICQoLDA0ODw==` (the bytes 0 to 15), signs

```
RAVE-API-1
POST
/api/v1/handshake

10.0.0.5
1797379200
AAECAwQFBgcICQoLDA0ODw==
e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
```

and sends

```
Authorization: RAVE-PAIR user="lab-a:alice", key="hSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=", time="1797379200", nonce="AAECAwQFBgcICQoLDA0ODw==", mac="LfEnV0WUgLjdEghTIB000MLcMdd392LWHyF9LNVLNEI="
```

A new job at the same time, with the nonce `EBESExQVFhcYGRobHB0eHw==` (the bytes 16 to 31)
and the body `{"type":"rave_session","port":null}` (SHA-256
`5b55f81b9ed34c4dcda4d7eb24977f857262d0bc9a484a941f42648eba8a04f5`), signs

```
RAVE-API-1
POST
/api/v1/jobs

10.0.0.5
1797379200
EBESExQVFhcYGRobHB0eHw==
5b55f81b9ed34c4dcda4d7eb24977f857262d0bc9a484a941f42648eba8a04f5
```

and sends

```
Authorization: RAVE-HMAC-SHA256 user="lab-a:alice", time="1797379200", nonce="EBESExQVFhcYGRobHB0eHw==", mac="v+dNC/e06UieHcngWcHudfOsMQrJ9zeKnRva6nHsP64="
```

A 202 reply with the body

```
{"job":{"id":"job-261216-000000-AB12","type":"rave_session","meta":null,"status":"starting","host":null,"port":null,"url":null,"created":"2026-12-16T00:00:00Z","owner":{"user":"lab-a:alice","you":true},"error":null}
```

(SHA-256 `a9be5958f62c0214b382b6117008ff65de21e4edc08dd2c99ed8654b3b900202`) carries

```
X-RAVE-MAC: gLAqrNzREZRGDP/01Ll5HTvlv1NK1t283vNlkf+oYjk=
```

`remote_hkdf()` also gives RFC 5869's test case 1.

## Not in version 1

- HTTPS, or encrypted bodies. Should file transfer need privacy, bodies can be encrypted
  with AES-GCM under a key derived from Z, which both sides have already.
- Job types other than `rave_session` (pipelines, `rave run`, JupyterLab, an MCP server),
  and `/files`. A server lists the types it runs in `capabilities.jobs`.
- Key expiry, rate limits, and moving a user to another group (the server user deletes
  the user and adds them again).
