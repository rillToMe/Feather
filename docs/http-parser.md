# Feather HTTP/1.1 Request Parser

Safe HTTP/1.1 request parser implemented in Goose. It converts a read-only byte slice into an existing `HttpRequest`. The parser itself does not use TCP, sockets, routing, or middleware; the minimal TCP server in `docs/tcp-transport.md` calls it.

## Public API

```goose
enum ParseStatus {
    Ok,
    Incomplete,
    Error
}

enum ParseError {
    NoError,
    MalformedLineEnding,
    MalformedRequestLine,
    UnsupportedMethod,
    UnsupportedVersion,
    TargetTooLong,
    MalformedHeader,
    InvalidHeaderName,
    InvalidHeaderValue,
    MissingHost,
    DuplicateHost,
    InvalidHost,
    InvalidContentLength,
    ContentLengthOverflow,
    ConflictingContentLength,
    BodyTooLarge,
    UnsupportedTransferEncoding,
    ConflictingFraming
}

struct ParseResult {
    status: ParseStatus,
    error: ParseError,
    consumed: i64
}

fn parse_request(input: const u8[:], request: HttpRequest&) -> ParseResult
```

### Result contract

- `status == ParseStatus.Ok`: `request` is filled, `error == ParseError.NoError`, and `consumed` is the exact number of input bytes belonging to the parsed request.
- `status == ParseStatus.Incomplete`: input ended before a complete request line, header section, or declared body was available. `error == ParseError.NoError`, `consumed == 0`, and `request` is not modified.
- `status == ParseStatus.Error`: input is malformed, ambiguous, unsupported, or exceeds a fixed limit. `error` identifies the reason, `consumed == 0`, and `request` is not modified.
- On success, bytes after `consumed` are not consumed or validated. A caller may parse the next request with `input[result.consumed..input.len]`. This keeps pipelined or concatenated requests intact.

`input` is `const u8[:]`, so string literals, `u8[]`, `u8[..k]`, and `u8[>..]` all work without copying at the call site.

## Request line

Accepted syntax:

```text
METHOD SP request-target SP HTTP-version CRLF
```

- Methods are matched case-sensitively against `GET`, `HEAD`, `POST`, `PUT`, `DELETE`, `CONNECT`, `OPTIONS`, `TRACE`, and `PATCH`.
- Versions are exactly `HTTP/1.0` or `HTTP/1.1`.
- Request target is non-empty, contains only printable ASCII bytes (`0x21`-`0x7E`), and must fit `MAX_HTTP_TARGET_LEN` (2048 bytes). The length is checked before appending to `HttpRequest.target`.
- Method token characters must be valid HTTP token characters. Unknown valid tokens return `UnsupportedMethod`; invalid token syntax returns `MalformedRequestLine`.
- Missing separators, empty method or target, extra spaces, or extra tokens return `MalformedRequestLine`.
- Any version other than `HTTP/1.0` or `HTTP/1.1` returns `UnsupportedVersion`.

## Headers

- Every line must end with CRLF. Bare LF, bare CR, and CR not followed by LF return `MalformedLineEnding`. A trailing CR at end of input is `Incomplete`, not malformed.
- Header lines use `name: value` syntax. A missing colon or a line starting with space/tab (obs-fold) returns `MalformedHeader`.
- Header names must be non-empty and contain only RFC HTTP token characters. Invalid names return `InvalidHeaderName`. Original name casing is preserved.
- Optional leading and trailing SP/HTAB around the header value are removed. Internal bytes are preserved.
- Header value bytes must be HTAB, visible ASCII, or obs-text (`0x80`-`0xFF`). Other control bytes, including NUL and DEL, return `InvalidHeaderValue`.
- CR/LF cannot be stored inside a header value: line breaks always delimit lines, bare CR/LF is rejected by the line scanner, and obs-fold continuation lines are rejected. A syntactically valid sequence of multiple header lines is parsed as multiple headers.
- Empty header values are valid and stored as empty strings.
- Header names are matched ASCII case-insensitively for special handling (`Host`, `Content-Length`, `Transfer-Encoding`). Ordinary headers and duplicate ordinary headers are preserved in order.
- HTTP/1.1 requires exactly one non-empty `Host` header:
  - missing `Host` returns `MissingHost`
  - more than one `Host` returns `DuplicateHost`
  - empty `Host` value returns `InvalidHost`
- HTTP/1.0 does not require `Host`.

## Message framing and body

Only `Content-Length` framing is supported.

- `Content-Length` values must be non-empty decimal digits only. Empty values, signs, whitespace inside the value, commas, and non-digits return `InvalidContentLength`.
- Parsing uses a checked digit loop with an explicit i64 overflow guard. Values above `9223372036854775807` return `ContentLengthOverflow` without aborting.
- Multiple `Content-Length` headers:
  - identical numeric values are accepted and both header entries are preserved
  - differing values return `ConflictingContentLength`
- `Content-Length` greater than `MAX_HTTP_BODY_LEN` (8192) returns `BodyTooLarge` immediately, before waiting for body bytes.
- Any `Transfer-Encoding` header without `Content-Length` returns `UnsupportedTransferEncoding`. Chunked transfer encoding is not implemented.
- Any request containing both `Content-Length` and `Transfer-Encoding` returns `ConflictingFraming`, regardless of header order or value.
- With a valid `Content-Length`, fewer available body bytes than declared returns `Incomplete`. Partial body bytes are not appended to the destination.
- Body bytes are copied verbatim after checking the length against both `MAX_HTTP_BODY_LEN` and `HttpRequest.body.cap`. Binary bytes including `0` and `255` are preserved.
- With no `Content-Length`, the body length is zero and the parser consumes up to the end of the header section. Extra bytes remain for the caller.
- With a body, `consumed` ends exactly after the declared body bytes. Extra bytes after the body remain unconsumed.

## Error precedence

- Line ending errors are detected while scanning each line.
- Request line errors are checked before any header parsing.
- `Content-Length` syntax, overflow, conflict, and size errors are reported as each `Content-Length` header is parsed.
- `Host` errors are reported while parsing the `Host` header.
- Framing conflicts (`ConflictingFraming` / `UnsupportedTransferEncoding`) are checked after all headers are read.
- `MissingHost` is checked after framing checks for HTTP/1.1.

## Buffer safety

- `input` is only read within `0..input.len`; no slice is created past its length.
- `HttpRequest.target` is cleared and appended only after checking `target_len <= MAX_HTTP_TARGET_LEN`.
- `HttpRequest.body` is appended only after checking `Content-Length <= MAX_HTTP_BODY_LEN` and `available >= Content-Length`.
- Header values and names are copied into owned `u8[]` fields through `add_header`; the parser never keeps slices into `input`.
- The destination `HttpRequest` is built locally and copied into `request` only after parsing succeeds, so error and incomplete results leave the caller's request untouched.
- No runtime capacity abort is used for malformed or oversized input.

## Example

```goose
import feather from "../src";

fn main() {
    var request = HttpRequest {
        method: HttpMethod.Get,
        target: "",
        version: HttpVersion.Http11,
        body: "",
        headers: []
    };

    let input = "POST /submit HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nhello";
    let result = parse_request(input, request);

    if result.status == ParseStatus.Ok {
        print(request.method, " ", request.target, " ", request.body);
        print("Consumed: ", result.consumed);
    } else if result.status == ParseStatus.Incomplete {
        print("Need more bytes");
    } else {
        print("Parse error: ", result.error);
    }
}
```

Run the parser tests:

```powershell
$cc = 'E:\Tools\msys2\clang64\bin\clang.exe'
goose run tests/http_parser_test.goose --cc $cc
```

## Security decisions

- Reject conflicting `Content-Length` values.
- Reject any `Content-Length` plus `Transfer-Encoding` combination.
- Reject all `Transfer-Encoding` headers because chunked parsing is not implemented.
- Reject bare CR/LF and obs-fold line continuations.
- Validate header names against HTTP token characters.
- Validate header value bytes and reject control characters.
- Parse `Content-Length` with explicit overflow detection.
- Require a single non-empty `Host` header for HTTP/1.1.
- Check target/body lengths before any append and never depend on limited-array aborts.
- Leave extra bytes after the parsed request unconsumed.

## Known limitations

- Response parsing is not implemented yet.
- Chunked transfer encoding is not supported and is explicitly rejected.
- Obs-fold header continuations are rejected.
- There is no separate maximum header count or header line length; the input slice length bounds total input. The caller should enforce transport-level limits.
- Request-target contents are checked for length and control bytes, not full URI syntax.
- `Host` syntax is not fully validated; only presence, uniqueness, non-emptiness, and header byte validity are checked.
- Multiple identical `Content-Length` headers are accepted per RFC allowance and preserved; callers wanting strict rejection of duplicate `Content-Length` can inspect the header list.
- Parsing one request per call; callers use `consumed` to parse buffered/pipelined input.
