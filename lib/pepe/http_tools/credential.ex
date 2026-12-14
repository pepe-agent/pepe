defmodule Pepe.HttpTools.Credential do
  @moduledoc """
  A way of signing in, set up once under a name and used by any number of fixed HTTP calls.

  Without it, a call that needs HTTP Basic has to carry the finished header, which means base64
  by hand, or a shell one-liner in a header field. Here the operator says what they actually
  have (a username and a password, a token, a header of the API's own) and Pepe builds the
  header at the moment of the call:

      "http_credentials": {
        "n8n": {
          "type": "basic",
          "username": "exec:op read 'op://Work/n8n/username'",
          "password": "exec:op read 'op://Work/n8n/password'"
        }
      }

  A call then says `"credential": "n8n"`. Every field takes what a header value takes: a
  `${ENV_VAR}`, an `exec:` or `file:` vault reference (`Pepe.Secrets.Vault`), or the literal
  text. The agent using the call never sees any of it.

  Types: `basic` (`username`, `password`), `bearer` (`token`) and `header` (`header`, the header's
  name, and `value`), for APIs with their own, such as `X-API-Key`.
  """

  alias Pepe.Config

  @fields %{"basic" => ~w(username password), "bearer" => ~w(token), "header" => ~w(header value)}
  @secret_fields ~w(password token value)
  @header_name ~r/^[A-Za-z0-9][A-Za-z0-9-]*$/

  @doc "The kinds there are, in the order they are offered."
  @spec types() :: [String.t()]
  def types, do: ~w(basic bearer header)

  @doc "The fields a kind asks for."
  @spec fields(String.t()) :: [String.t()]
  def fields(type), do: Map.get(@fields, type, [])

  @doc "Configured credentials as `%{name => map}`."
  @spec all() :: map()
  def all, do: Config.http_credentials()

  @doc "Keep only the fields the kind uses, trimmed. What gets saved."
  @spec normalize(map()) :: map()
  def normalize(map) do
    type = map["type"]

    for field <- fields(type), value = map[field], is_binary(value), String.trim(value) != "", into: %{"type" => type} do
      {field, String.trim(value)}
    end
  end

  @doc "Check a credential before it is saved, with a sentence fit to show whoever typed it."
  @spec validate(String.t(), map()) :: :ok | {:error, String.t()}
  def validate(name, map) do
    missing = fields(map["type"]) -- Map.keys(map)

    cond do
      not Pepe.HttpTools.valid_name?(name) ->
        {:error, "the name must be lowercase words joined by one underscore, like n8n or crm_api"}

      map["type"] not in types() ->
        {:error, "the type must be one of #{Enum.join(types(), ", ")}"}

      missing != [] ->
        {:error, "a #{map["type"]} credential also needs: #{Enum.join(missing, ", ")}"}

      map["type"] == "header" and not Regex.match?(@header_name, map["header"]) ->
        {:error, "`header` is the header's name, such as X-API-Key"}

      true ->
        :ok
    end
  end

  @doc "The header this credential puts on a call, or `:error` when a reference cannot be resolved."
  @spec header(map()) :: {:ok, {String.t(), String.t()}} | :error
  def header(%{"type" => "basic"} = map) do
    with {:ok, user} <- resolve(map["username"]),
         {:ok, password} <- resolve(map["password"]) do
      {:ok, {"Authorization", "Basic " <> Base.encode64(user <> ":" <> password)}}
    end
  end

  def header(%{"type" => "bearer"} = map) do
    with {:ok, token} <- resolve(map["token"]) do
      {:ok, {"Authorization", "Bearer " <> String.replace_prefix(token, "Bearer ", "")}}
    end
  end

  def header(%{"type" => "header"} = map) do
    with {:ok, value} <- resolve(map["value"]) do
      {:ok, {map["header"], value}}
    end
  end

  def header(_map), do: :error

  defp resolve(value) do
    case Config.interpolate(value) do
      resolved when is_binary(resolved) and resolved != "" -> {:ok, resolved}
      _ -> :error
    end
  end

  @doc "The secret fields typed in as they are, as `{field, value}`, for `Pepe.Secrets.warning/2`."
  @spec plaintext(map()) :: [{String.t(), String.t()}]
  def plaintext(map) do
    for field <- @secret_fields, value = map[field], Pepe.Secrets.plaintext?(value), do: {field, value}
  end

  @doc "The names of the calls that use a credential."
  @spec used_by(String.t()) :: [String.t()]
  def used_by(name) do
    for {call, %{"credential" => ^name}} <- Pepe.HttpTools.all(), do: call
  end
end
