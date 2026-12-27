# best-tempmail for Elixir

Disposable email inboxes for automated tests. Create a throwaway address, wait for the
email, and get the verification code or the link to click. No dependencies.

```elixir
# mix.exs
{:best_tempmail, "~> 1.0", only: :test}
```

```elixir
client = BestTempmail.new(api_key: System.get_env("BTM_API_KEY"))

{:ok, code} =
  BestTempmail.with_inbox(client, fn inbox ->        # deleted afterwards, even if this raises
    sign_up(inbox["address"])
    BestTempmail.wait_for_code!(client, inbox["address"], timeout: 60, filters: [subject: "verify"])
  end)
```

Get a key at [best-tempmail.com/api](https://best-tempmail.com/api). Without one the free
tier applies.

## What the wait does right

- It looks at mail that **already arrived** before long-polling, so a fast email is never missed.
- With a filter it polls the listing instead, because the long poll cannot filter.
- The timeout is yours: it keeps waiting across as many 50-second polls as it takes.
- `wait_for_code` returns an `ExtractionError` if the mail held no code, never an empty code.

## Search

```elixir
BestTempmail.list_messages(client, address,
  from: "github", subject: "verify", to: "+signup", body: "click", exclude_from: "newsletter",
  attachment_type: "pdf", has_code: true, order: :oldest, limit: 50)
```

An unknown option returns an `ArgumentError`, so a typo never quietly matches everything.

## Errors

Functions return `{:ok, value}` or `{:error, exception}`; `create_inbox!`, `wait_for_message!` and
`wait_for_code!` raise instead. Exceptions: `BestTempmail.APIError` (`status`, `server_message`,
`request_id`, `retry_after`), `NoMessageError`, `ExtractionError` (`message_id`),
`InvalidSignatureError`, `TransportError`. Deleting an inbox that is already gone returns `:ok`.
`inspect(client)` never shows your key.

## Webhooks

```elixir
# timestamp and signature come from the delivery's headers
{:ok, event} = BestTempmail.verify_webhook(secret, timestamp, signature, raw_body)
```

Pass the raw body exactly as received. It returns an `InvalidSignatureError` on a bad signature
or a timestamp more than 5 minutes off.

## Tests

```sh
python3 test/mock_server.py 8765 &
mix test
```

MIT licensed.
