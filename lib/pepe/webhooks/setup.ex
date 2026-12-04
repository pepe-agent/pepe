defmodule Pepe.Webhooks.Setup do
  @moduledoc """
  A channel connection built from what its provider declares in `config_schema/0`, so a
  channel that arrives as a plugin can be set up without writing any command of its own.

  Besides what the dashboard reads (`"key"`, `"label"`, `"type"`, `"hint"`), a field may say:

    * `"required"` - `true` when a connection cannot be created without it.
    * `"default"` - used when the field is not given. `{slug}` and `{SLUG}` stand for the
      connection's name, so a secret can default to an environment variable of its own
      (`"${WA_TOKEN_{SLUG}}"`).
  """

  alias Pepe.Webhooks

  @doc "A field's name as a command line flag, without the leading dashes."
  @spec flag(map()) :: String.t()
  def flag(%{"key" => key}), do: String.replace(key, "_", "-")

  @doc "The fields a channel declares. A provider that declares none is set up from the common options alone."
  @spec schema(String.t()) :: [map()]
  def schema(provider), do: optional(provider, :config_schema, [])

  @doc "A channel's name for people, or its identifier when it gives none."
  @spec title(String.t()) :: String.t()
  def title(provider), do: optional(provider, :label, provider)

  defp optional(provider, callback, otherwise) do
    mod = Webhooks.provider(provider)

    if Code.ensure_loaded?(mod) and function_exported?(mod, callback, 0),
      do: apply(mod, callback, []),
      else: otherwise
  end

  @doc """
  The connection entry for `provider`, from the options common to every channel and the
  provider's own `fields` (a `%{key => value}` map). `{:error, {:missing, field}}` when a
  required field was neither given nor has a default.
  """
  @spec build(String.t(), String.t(), keyword(), map()) :: {:ok, map()} | {:error, {:missing, map()}}
  def build(provider, slug, opts, fields) do
    with {:ok, config} <- config(schema(provider), slug, fields) do
      mode = if opts[:mode] == "admin", do: "admin", else: "support"
      support? = mode == "support"

      # Support, the default, is for strangers: it never learns and keeps no history.
      {:ok,
       compact(%{
         "provider" => provider,
         "project" => present(opts[:project]),
         "agent" => opts[:agent],
         "mode" => mode,
         "commands" => Keyword.get(opts, :commands, not support?),
         "trainers" => trainers(opts[:trainers], support?),
         "approvers" => Webhooks.parse_trainers(opts[:approvers]),
         "ephemeral" => Keyword.get(opts, :ephemeral, support?),
         "agent_switch_locked" => Keyword.get(opts, :agent_switch_locked, false),
         "session_ttl_min" => opts[:ttl_min],
         "config" => config
       })}
    end
  end

  defp trainers(nil, support?), do: if(support?, do: [])

  # Given but blank, as an unset variable leaves it, is nobody. It must not open training up.
  defp trainers(given, support?) do
    if String.trim(given) == "", do: [], else: Webhooks.parse_trainers(given) || if(support?, do: [])
  end

  defp config(schema, slug, fields) do
    Enum.reduce_while(schema, {:ok, %{}}, fn field, {:ok, config} ->
      value = present(fields[field["key"]]) || default(field["default"], slug)

      cond do
        value -> {:cont, {:ok, Map.put(config, field["key"], value)}}
        field["required"] == true -> {:halt, {:error, {:missing, field}}}
        true -> {:cont, {:ok, config}}
      end
    end)
  end

  defp default(template, slug) when is_binary(template),
    do: template |> String.replace("{slug}", slug) |> String.replace("{SLUG}", env_name(slug))

  defp default(_template, _slug), do: nil

  defp env_name(slug), do: slug |> String.upcase() |> String.replace(~r/[^A-Z0-9_]/, "_")

  defp present(value) when is_binary(value), do: if(String.trim(value) != "", do: value)
  defp present(value), do: value

  defp compact(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)
end
