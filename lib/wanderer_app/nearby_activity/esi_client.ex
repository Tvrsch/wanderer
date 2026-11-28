defmodule WandererApp.NearbyActivity.EsiClient do
  @moduledoc """
  Public ESI routes used by nearby activity.

  `WandererApp.Esi.ApiClient` returns only the body and sends no compatibility date. These routes
  need both: `Last-Modified` names the hour a kills response covers, and the skyhook and
  sovereignty routes answer 404 to requests without a recent `X-Compatibility-Date`.
  """

  require Logger

  @compatibility_date "2026-11-19"
  @contact "(wanderer-industries@proton.me; +https://github.com/wanderer-industries/wanderer)"

  @type response :: %{
          body: term(),
          last_modified: DateTime.t() | nil,
          expires: DateTime.t() | nil
        }

  @spec system_kills() :: {:ok, response()} | {:error, term()}
  def system_kills, do: get("/universe/system_kills")

  @spec raidable_skyhooks() :: {:ok, response()} | {:error, term()}
  def raidable_skyhooks, do: get("/skyhooks/raidable")

  @spec sovereignty_systems() :: {:ok, response()} | {:error, term()}
  def sovereignty_systems, do: get("/sovereignty/systems")

  @spec market_prices() :: {:ok, response()} | {:error, term()}
  def market_prices, do: get("/markets/prices")

  @doc false
  def compatibility_date, do: @compatibility_date

  defp get(path) do
    options =
      [
        base_url: "https://esi.evetech.net",
        finch: WandererApp.Finch.ESI.General,
        url: path,
        headers: [
          {"x-compatibility-date", @compatibility_date},
          {"user-agent", "Wanderer/#{WandererApp.Env.vsn()} #{@contact}"}
        ],
        retry: false,
        receive_timeout: 30_000
      ]
      |> Keyword.merge(Application.get_env(:wanderer_app, :esi_req_options, []))

    case Req.get(options) do
      {:ok, %Req.Response{status: 200} = response} ->
        {:ok,
         %{
           body: response.body,
           last_modified: header_time(response, "last-modified"),
           expires: header_time(response, "expires")
         }}

      {:ok, %Req.Response{status: 404}} ->
        {:error, :not_found}

      {:ok, %Req.Response{status: status}} when status in [420, 429] ->
        {:error, :rate_limited}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp header_time(response, name) do
    with [value | _] <- Req.Response.get_header(response, name),
         {:ok, parsed} <- parse_http_date(value) do
      parsed
    else
      _ -> nil
    end
  end

  @doc false
  def parse_http_date(value) when is_binary(value) do
    case Timex.parse(value, "{RFC1123}") do
      {:ok, %DateTime{} = parsed} ->
        {:ok, parsed |> DateTime.to_unix() |> DateTime.from_unix!()}

      {:ok, %NaiveDateTime{} = parsed} ->
        {:ok, parsed |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second)}

      _ ->
        :error
    end
  end

  def parse_http_date(_value), do: :error
end
