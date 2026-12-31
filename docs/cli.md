# CLI

Use `./run.sh cli --help` from a checkout or extracted release. For repeated
commands, run `dist/pupler-cli` directly from a built checkout. The default
server is `http://127.0.0.1:5995`. Override it with `--base-url` or
`PUPLER_BASE_URL`. Use `PUPLER_API_KEY` for personal keys or
`PUPLER_USERNAME` and `PUPLER_PASSWORD` to open a temporary session.
Use `--json` for machine-readable output.

## Receipt repair

```bash
# List the items on one receipt
./run.sh cli receipt-items list --receipt-id 1

# Fix a receipt total or store name
./run.sh cli receipts update 1 --store-name "K-Citymarket" --total-amount 61.12

# Fix one receipt item
./run.sh cli receipt-items update 17 --product-id 42 --quantity 1.038 --line-total 1.92

# Remove a mistaken receipt item
./run.sh cli receipt-items delete 17
```

## CLI inventory item linking

Inventory items can be linked to products and receipt line items. This is useful
when an item was created manually and later needs to point at the product catalog
or the original receipt row.

First look up the IDs.

```bash
./run.sh cli products list --name Milk
./run.sh cli receipt-items list --receipt-id 1
./run.sh cli inventory-items list --name Milk
```

Link an inventory item to a product or receipt item.

```bash
./run.sh cli inventory-items update 7 --product-id 42
./run.sh cli inventory-items update 7 --receipt-item-id 17
```

Both links can be changed together.

```bash
./run.sh cli inventory-items update 7 --product-id 42 --receipt-item-id 17
```

Clear links by passing `null` to nullable fields.

```bash
./run.sh cli inventory-items update 7 --product-id null
./run.sh cli inventory-items update 7 --receipt-item-id null
```

Expiration dates also live on inventory items.

```bash
./run.sh cli inventory-items update 7 --expires-at 2026-05-01T00:00:00.000Z
./run.sh cli inventory-items update 7 --expires-at null
```

## Todo cards

Create a named todo list, then use its ID when adding or listing todos.

```bash
./run.sh cli todo-lists create --name "Home"
./run.sh cli todos create --todo-list-id 2 --title "Water plants"
./run.sh cli todos list --todo-list-id 2
./run.sh cli todos update 7 --status 2
./run.sh cli todo-lists update 2 --hidden true
```

New lists are private to their creator. Share a card from the Todos page to give
someone a [list role](access.md#sharing-lists-and-inviting-users). Hiding a card
only affects your own view.

Todo-list membership roles are integers. Use `1` for Viewer, `2` for Editor,
`3` for Contributor and `4` for Manager. The codes preserve compatibility with older clients.
Supply an explicit list ID when creating a todo.

## Puplerbar

`pupler-cli tracker` reads newline-delimited JSON on standard input and
writes one reply per command. The [desktop widget](../omarchy/README.md)
uses this interface and a separate, private configuration file.
