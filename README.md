# Feather

Experimental HTTP framework written primarily in Goose.

## Layout

```text
feather/
├── src/
│   ├── feather.goose   # package entry point
│   └── http.goose      # HTTP primitives, response builder, serialization, parser
├── examples/           # runnable Goose examples
├── tests/              # assert-based Goose tests
├── docs/
│   ├── goose-findings.md
│   ├── http-parser.md
│   ├── http-primitives.md
│   └── http-serialization.md
└── README.md
```

## Requirements

Goose v2026.6 or compatible compiler on `PATH`.

## Run

```text
goose check src/feather.goose
goose run tests/http_primitives_test.goose
goose run tests/http_serialization_test.goose
goose run tests/http_parser_test.goose
goose run examples/response_builder.goose
goose run examples/http_serialization.goose
```

See `docs/http-primitives.md` for the public API, `docs/http-serialization.md` for HTTP/1.1 serialization, `docs/http-parser.md` for HTTP/1.1 request parsing, and `docs/goose-findings.md` for verified Goose language behavior and limitations.
