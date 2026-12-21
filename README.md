# Feather

Experimental HTTP framework written primarily in Goose.

## Layout

```text
feather/
├── src/
│   ├── feather.goose   # package entry point
│   └── http.goose      # HTTP primitives and response builder
├── examples/           # runnable Goose examples
├── tests/              # assert-based Goose tests
├── docs/
│   ├── goose-findings.md
│   └── http-primitives.md
└── README.md
```

## Requirements

Goose v2026.6 or compatible compiler on `PATH`.

## Run

```text
goose check src/feather.goose
goose run tests/http_primitives_test.goose
goose run examples/response_builder.goose
```

See `docs/http-primitives.md` for the public API and `docs/goose-findings.md` for verified Goose language behavior and limitations.
