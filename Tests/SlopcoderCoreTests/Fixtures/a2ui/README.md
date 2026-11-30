# A2UI conformance fixtures

Vendored from [google/A2UI](https://github.com/google/A2UI) at commit
`36725eee042da90c526f469f94246f96e16fdc35` by `tools/a2ui/vendor_conformance.py`. Do not edit these files;
regenerate them:

```sh
/workspace/home/a2ui/tools/venv/bin/python -I tools/a2ui/vendor_conformance.py <path-to-A2UI-checkout>
```

The upstream material is Apache-2.0 (see `LICENSE`); we vendor only the
specification's JSON schemas, the basic catalog, the conformance suites and the
test data they name.

Layout mirrors upstream's repository, so a path a suite names resolves against
this directory the way it does against upstream (core suites use
repository-relative paths; `test_data/...` paths are relative to
`conformance/`). The YAML suites are converted to JSON:

- YAML 1.2 core schema (so `yes`, `on`, `2026-01-01`, `010` stay strings or
  decimal integers as written), object key order as written, anchors expanded,
  duplicate keys rejected. `1.0` stays a float (`1.0`) and `1` an integer.
- JSON has no NaN or infinity; those values are written as
  `{"$nonFiniteNumber": "NaN" | "Infinity" | "-Infinity"}`.

`UPSTREAM.json` records the commit, the case count of each suite and a SHA-256
of every file. The Swift repository takes a byte-identical copy of this
directory; compare `UPSTREAM.json` to check two copies agree.
