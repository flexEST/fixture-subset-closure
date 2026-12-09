# Fixture Subset Closure

Pull a small, reusable QA fixture out of a synthetic relational JSON bundle. Choose the records a test starts with, and the tool keeps those records plus the parent records they require. Unrelated rows stay out. Missing parents are reported rather than producing a fixture that breaks when loaded.

## Try it

Perl 5.30+ with core modules. No database, packages, or network access required.

```sh
perl closure.pl examples/warehouse.json > fixture.json
prove -v t
```

The demo keeps **6 of 9 rows**: two shipments, one shipment item, two staff records, and one warehouse. One shipment has a null region in a composite foreign key, so its warehouse lookup is skipped. The two staff records refer to each other; the closure visits each once.

## Input

A single UTF-8 JSON document contains a `tables` object and a `seeds` array. Each table defines its ordered `primary_key` columns, optional `foreign_keys`, and `rows`. Seed keys are always arrays, even for one-column keys.

```json
{
  "tables": {
    "customers": {
      "primary_key": ["region", "customer_id"],
      "rows": [{"region": "north", "customer_id": 7}]
    },
    "orders": {
      "primary_key": ["order_id"],
      "foreign_keys": [
        {"columns": ["customer_region", "customer_id"], "table": "customers"}
      ],
      "rows": [{"order_id": "demo-1", "customer_region": "north", "customer_id": 7}]
    }
  },
  "seeds": [{"table": "orders", "key": ["demo-1"]}]
}
```

- Each foreign key targets the other table's full primary key in order. Foreign-key columns must be present; under SQL **MATCH SIMPLE**, any explicit null skips the lookup.
- Use string keys or integers in the interoperable JSON range (±9,007,199,254,740,991); represent larger identifiers as strings. A numeric key and a quoted string key are different. Null, booleans and structured values cannot be primary or seed keys.
- The tool follows outbound references, not inbound children. To include an order's line items, seed the line items.
- It orders rows by their canonical JSON key tuples, not numeric or database collation order. It preserves all table schemas and full selected rows. Output can be fed back as input.
- All rows are structurally validated, but only selected rows are checked for referential closure. This is not a SQL loader or whole-database consistency checker; cycles are handled for selection, not for database insert order. It operates in memory and does not redact or anonymize data. Use synthetic fixtures only.

| Exit | Meaning |
| --- | --- |
| 0 | Closed fixture written to standard output |
| 1 | Missing seed or referenced row; diagnostics only |
| 2 | Invalid input or invocation; diagnostics only |

MIT license.
