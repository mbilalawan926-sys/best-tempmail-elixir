defmodule BestTempmail.APIError do
  @moduledoc "The API answered with a non-2xx status."
  defexception [:status, :server_message, :request_id, :retry_after, :upgrade]

  @impl true
  def message(e) do
    IO.iodata_to_binary([
      "best-tempmail: #{e.status}",
      if(e.server_message not in [nil, ""], do: ": #{e.server_message}", else: []),
      if(e.retry_after, do: " (retry after #{e.retry_after}s)", else: []),
      if(e.upgrade, do: " (see #{e.upgrade})", else: []),
      if(e.request_id, do: " [request #{e.request_id}]", else: [])
    ])
  end

  def not_found?(%__MODULE__{status: s}), do: s == 404
  def rate_limited?(%__MODULE__{status: s}), do: s == 429
end

defmodule BestTempmail.NoMessageError do
  @moduledoc "No matching message arrived within the timeout."
  defexception [:message]
end

defmodule BestTempmail.ExtractionError do
  @moduledoc "A message arrived, but no code or action link could be found in it."
  defexception [:message, :message_id, :confidence]
end

defmodule BestTempmail.InvalidSignatureError do
  @moduledoc "A webhook delivery failed verification."
  defexception [:message]
end

defmodule BestTempmail.TransportError do
  @moduledoc "The request never got an answer, or the answer was not JSON."
  defexception [:message, :reason]
end
