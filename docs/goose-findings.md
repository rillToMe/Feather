# Goose Language Findings

Investigated against the installed compiler:

```text
goose v2026.6 (runtime 7dae532b125a)
```

Evidence came from the installed documentation (`docs/reference.md`, `docs/goose_spec.md`), standard library sources, existing samples, and isolated probe programs compiled and run with `goose run` / `goose check`.

## Verified language features

### Structs, enums, and functions

- Structs and fixed-mode enums work as documented. Enum variants compare with `==` / `!=`.
- Functions are free functions. UFCS (`value.function(...)`) works, but there are no methods or `impl` blocks.
- `assert(condition)` aborts on failure; `print(...)` renders values; `format(out, ...)` and `str(...)` build text/byte arrays.
- `format(out, value)` appends the decimal text of an integer to a growing limited byte array (verified with `var temp: u8[..32] = []; format(temp, 12345);`).
- Generic functions can use `out.cap`, `out.len`, `out.append(...)`, and `out.resize(...)`. `.cap` is only available on limited arrays, so a generic function that uses `out.cap` instantiates for `u8[..k]` and `u8[..]` but not for grow-only `u8[>..]`.
- Function overloading by parameter count and parameter types works, including multiple generic `serialize_response` overloads with `HttpMethod` and `HttpVersion` parameters.
- A function can return a struct with a fixed-size prefix and a resizable final field; `make_get_request() -> HttpRequest` worked.
- `const T&` parameters can read structs containing resizable fields without copying. Whole-value assignment through a reference works for such structs (`request = copy(parsed)`), which lets the parser build a local `HttpRequest` and publish it only on success.
- `const u8[:]` slices support indexing (`input[i]`), range slicing (`input[a..b]`), and open-ended slicing (`input[a..]`). Slices taken from an input slice work as `const u8[:]` arguments and can be appended into limited byte arrays.
- C-like enums with many variants compile and compare with `==` / `!=`; structs containing only scalars and C-like enums return by value and copy implicitly.
- `i64` maximum literal `9223372036854775807` is accepted and usable in arithmetic overflow guards.
- `while` loops support `continue`, `&&` short-circuit conditions, and early `return`.
- `for i in NAME` works where `NAME` is a top-level integer constant.
- Top-level `let NAME = value;` constants can be used as compile-time array capacities (`u8[..MAX_HTTP_BODY_LEN]`).

### Array family

- `T[k]`: fixed length, fixed size.
- `T[]`: variable size, fixed length after construction. It is frozen: fields or locals of this type cannot be reassigned, and `.clear()` is not available on `u8[]`.
- `T[..k]`: limited array with compile-time capacity `k`, inline and fixed-size. It supports `push`, `append`, `clear`, `pop`, `len`, `cap`, `resize`, and whole assignment if the new length fits capacity. Exceeding capacity aborts at runtime with `limited array capacity exceeded`.
- `T[..]`: limited array with runtime-chosen capacity (`var buf: u8[..] = [..64];`); variable-size class because its capacity metadata is constructed at runtime. `.cap` returns the chosen capacity; `push`, `append`, `clear`, `resize`, and `len` work.
- `T[>..]`: grow-only resizable array. It supports `push`, `append`, `pop`, `pop_n`, `resize`, and `clear` where the compiler proves no live reference/slice into it would be invalidated. `.cap` is not available on `T[>..]` (error: `.cap is not available on u8[>..]`); `append` grows the array instead of rejecting at a fixed ceiling.
- `T[>..<]`: grow-shrink resizable array; references into it may live only in variables, not in stored fields or elements.
- Arrays of variable-size elements are sequential: they can be iterated and appended, but cannot be indexed or `pop`ped. `HttpHeader[>..]` is sequential because `HttpHeader` contains `u8[]` fields.
- `.remove()` is not an array member. Header removal uses a temporary array plus explicit `copy(...)`.
- Array equality compares length then elements, including between different array kinds/slices with the same element type.

### Copying and ownership

- Fixed-size values copy implicitly.
- Non-fixed values (`T[]`, `T[..]`, `T[>..]`, structs containing them) never copy implicitly at value-typed destinations. An explicit `copy(x)` is required.
- `copy(x)` accepts a value or reference, not a slice. `copy(slice)` is rejected with `copy takes a value or a reference, not a slice`.
- A read-only slice parameter (`const u8[:]`) accepts string literals, `u8[]`, `u8[..k]`, and `u8[>..]` without copying at the call boundary.
- Copying a slice into an owned `u8[]` works with `str(slice)`, which constructs the bytes directly at the destination. Probe verified exact byte preservation, including bytes `0` and `255`.
- Whole assignment of a resizable array, or a struct whose tail is resizable, is clear-then-construct. The right-hand side may not reference the assigned array. Computing new contents in a separate variable and assigning `copy(...)` works.
- A struct with a fixed-size prefix and a resizable final field can be copied with `copy(...)`. A resizable struct with a variable-size prefix fails at codegen with `copying this resizable value is unsupported (variable-size prefix)`.

### References, slices, and lifetimes

- `T&` is a non-null reference; `T?` is a nullable reference. `.=` binds/rebinds references; `.==` compares reference identity.
- `T[:]` is a slice/view with a static lifetime root. No lifetime annotations are written.
- Returning a slice from a function is allowed when its root is caller-visible. A slice read from a container is rooted at the container variable.
- The compiler rejects shrinking an array while a live slice rooted at it exists. Verified error:
  `cannot call remove_header, which shrinks hs while v is still used: it may hold a reference or slice into it`.
- References into grow-only arrays remain valid across `push`; verified a header-value slice stayed valid after adding another header.

### Struct layout restrictions

- In an ordinary struct, a resizable field (`T[>..]`, `T[>..<]`) must be the final field. A second resizable field is rejected:
  `resizable field ... must be the final field; use root struct for independently stored fields`.
- An ordinary struct cannot hold a resizable field after variable-size fields for practical use:
  - Passing the resizable field to a function expecting `T[>..]&` is rejected:
    `cannot reference a resizable value nested in a variable-size prefix or an ADT payload; reference the owning variable instead`.
  - Copying such a struct is rejected at codegen:
    `copying this resizable value is unsupported (variable-size prefix)`.
  - Direct member operations such as `r.headers.push(...)` can compile, but the layout still blocks the public header API that takes `HttpHeader[>..]&` and blocks copying the response/request.
- `root struct` allows multiple independently stored resizable fields in any order, but root owners cannot be returned or passed by value, cannot be copied, and cannot live inside another struct or array. That rules out `new_response(status) -> HttpResponse` with a root response.
- Fixed-size limited arrays (`u8[..k]`) provide inline struct-owned buffers that keep the struct's prefix fixed-size, allowing a resizable tail after them.

## Unsupported or unavailable APIs

- `.clear()` on `u8[]` (error: `.clear is not available on u8[]`).
- `.remove()` on arrays.
- `copy()` of a slice (`u8[:]`).
- Indexing or `pop` on sequential arrays (arrays of variable-size elements).
- Returning, passing, or nesting a `root struct` by value.
- Multiple resizable fields in an ordinary struct.
- Referencing a resizable field nested after a variable-size field through a reference parameter.

## Compiler version and verification commands

```text
goose version
goose check <file.goose>
goose run <file.goose>
```

All `src/`, `examples/`, and `tests/` Goose files were checked with `goose check`, and examples/tests were run with `goose run`.
