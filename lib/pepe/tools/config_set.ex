defmodule Pepe.Tools.ConfigSet do
  @moduledoc """
  Change a Pepe setting from chat - **fail-closed** config self-management.

  Only settings on the explicit allowlist below are editable; anything else is
  refused (secrets, tool allowlists, bot tokens, agent definitions, and plugins have
  their own guarded tools - `manage_agent`, `manage_channel`, `manage_mcp`,
  `manage_plugin`). Every value is
  validated before it's written. Calling with no `setting` returns the schema -
  the editable settings, their current values and what's accepted - so the agent
  can discover what's possible instead of guessing.
  """

  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]

  alias Pepe.Config

  @locales ~w(en pt_BR pt_PT es)

  @impl true
  def name, do: "config_set"

  @impl true
  def spec do
    function(
      "config_set",
      "Change a Pepe setting. Call with no arguments first to see the editable settings (the schema), their current values and accepted values. Only allowlisted settings can be changed - secrets and structural config go through their own tools (manage_agent, manage_channel, manage_mcp, manage_plugin).",
      %{
        "type" => "object",
        "properties" => %{
          "setting" => %{
            "type" => "string",
            "description" => "Which setting (omit to list the schema)."
          },
          "value" => %{"type" => "string", "description" => "The new value."}
        }
      }
    )
  end

  # The editable-settings allowlist: {setting, description, validate+write}.
  # Fail-closed: a setting not in this list cannot be changed from chat.
  defp schema do
    [
      {"default_model", "an existing model connection name", &set_default_model/1},
      {"default_agent", "an existing agent name", &set_default_agent/1},
      {"language", "system-message language: #{Enum.join(@locales, " | ")}", &set_language/1},
      {"timezone", "default IANA timezone for scheduled tasks (e.g. America/Sao_Paulo)", &set_timezone/1},
      {"telegram.require_mention", "true|false - in groups, reply only when @mentioned", &set_tg_flag("require_mention", &1)},
      {"telegram.enabled", "true|false - pause/resume the default bot without deleting it", &set_tg_flag("enabled", &1)},
      {"media.tts",
       "an existing model connection serving an OpenAI-compatible /audio/speech, to reply to a voice note with a voice note - or off",
       &set_media_tts/1},
      {"media.tts.voice", "the TTS voice name (e.g. alloy, nova) - media.tts must already be on", &set_media_tts_voice/1},
      {"media.audio.model",
       "an existing model connection to transcribe inbound voice notes with - or auto (unset: a connection already known to transcribe is used automatically)",
       &set_media_audio_model/1},
      {"secrets.expose_env",
       "env var NAME(S) (comma/space separated) to keep in your own shell past the scrub - " <>
         "e.g. OP_SERVICE_ACCOUNT_TOKEN, so you can run a vault CLI yourself. Additive; never a secret value", &set_expose_env/1},
      {"secrets.vault_env",
       "env var NAME(S) a vault command may see when Pepe resolves an exec: reference (a key in an HTTP call header, " <>
         "a model key) - e.g. OP_SERVICE_ACCOUNT_TOKEN for 1Password. Additive; never a secret value", &set_vault_env/1}
    ]
  end

  @impl true
  def run(%{"setting" => setting, "value" => value}, _ctx)
      when is_binary(setting) and is_binary(value) do
    case List.keyfind(schema(), setting, 0) do
      {^setting, _desc, write} ->
        write.(value)

      nil ->
        {:error,
         "setting #{setting} is not editable from chat (fail-closed). Editable: " <>
           Enum.map_join(schema(), ", ", &elem(&1, 0)) <>
           ". Agents/bots/MCP have their own tools."}
    end
  end

  def run(_args, _ctx), do: {:ok, render_schema()}

  ###
  ### setters (each validates, then writes)
  ###

  defp set_default_model(value) do
    if Config.get_model(value) do
      Config.set_default_model(value)
      {:ok, "default model -> #{value}"}
    else
      {:error, "no model connection named #{value}"}
    end
  end

  defp set_default_agent(value) do
    if Config.get_agent(value) do
      Config.set_default_agent(value)
      {:ok, "default agent -> #{value}"}
    else
      {:error, "no agent named #{value}"}
    end
  end

  defp set_language(value) do
    if value in @locales do
      Config.set_locale(value)
      {:ok, "language -> #{value}"}
    else
      {:error, "unsupported language #{value} (use one of: #{Enum.join(@locales, ", ")})"}
    end
  end

  defp set_timezone(value) do
    case DateTime.now(value) do
      {:ok, _} ->
        Config.set_default_timezone(value)
        {:ok, "timezone -> #{value}"}

      _ ->
        {:error, "unknown IANA timezone: #{value}"}
    end
  end

  defp set_tg_flag(flag, value) when value in ["true", "false"] do
    Config.put_telegram(Map.put(Config.telegram(), flag, value == "true"))
    {:ok, "telegram.#{flag} -> #{value}"}
  end

  defp set_tg_flag(flag, _value), do: {:error, "telegram.#{flag} must be true or false"}

  # Widen (never a secret value, just the NAMES) which env vars survive the scrub into the
  # agent's shell. The permission gate on config_set is the guard: the operator approves each
  # call, and tool-output redaction still masks the values, so a name added here lets the agent
  # *use* a token, not print it.
  defp set_expose_env(value) do
    with {:ok, names} <- env_names(value) do
      merged = Config.add_expose_env(names)
      {:ok, "secrets.expose_env -> #{Enum.join(merged, ", ")} (takes effect on your next command)"}
    end
  end

  # What a vault command run by Pepe itself may see. It does not put the variable in the
  # agent's shell: that is `expose_env`, a separate and wider decision.
  defp set_vault_env(value) do
    with {:ok, names} <- env_names(value) do
      merged = Config.add_vault_env(names)
      Pepe.Secrets.Vault.flush()
      {:ok, "secrets.vault_env -> #{Enum.join(merged, ", ")}"}
    end
  end

  defp env_names(value) do
    names = value |> String.split(~r/[,\s]+/, trim: true) |> Enum.reject(&(&1 == ""))

    cond do
      names == [] ->
        {:error, "give one or more env var names, e.g. OP_SERVICE_ACCOUNT_TOKEN"}

      Enum.any?(names, &(not env_name?(&1))) ->
        {:error, "not a valid env var name (use UPPER_SNAKE, e.g. OP_SERVICE_ACCOUNT_TOKEN)"}

      true ->
        {:ok, names}
    end
  end

  defp env_name?(name), do: Regex.match?(~r/\A[A-Z_][A-Z0-9_]*\z/, name)

  defp set_media_tts(value) when value in ["off", "none"] do
    Config.put_media("tts", %{})
    {:ok, "media.tts -> off"}
  end

  defp set_media_tts(value) do
    if Config.get_model(value) do
      voice = (Config.media()["tts"] || %{})["voice"] || "alloy"
      Config.put_media("tts", %{"model" => value, "voice" => voice})
      {:ok, "media.tts -> #{value} (voice: #{voice})"}
    else
      {:error, "no model connection named #{value}"}
    end
  end

  defp set_media_tts_voice(value) do
    case Config.media()["tts"] do
      %{"model" => model} when is_binary(model) ->
        Config.put_media("tts", %{"model" => model, "voice" => value})
        {:ok, "media.tts.voice -> #{value}"}

      _ ->
        {:error, "media.tts is off - set media.tts to a model connection first"}
    end
  end

  defp set_media_audio_model(value) when value in ["auto", "off", "none"] do
    Config.put_media("audio", Map.delete(Config.media()["audio"] || %{}, "model"))
    {:ok, "media.audio.model -> auto (a connection already known to transcribe is used, if any)"}
  end

  defp set_media_audio_model(value) do
    if Config.get_model(value) do
      Config.put_media("audio", Map.put(Config.media()["audio"] || %{}, "model", value))
      {:ok, "media.audio.model -> #{value}"}
    else
      {:error, "no model connection named #{value}"}
    end
  end

  ###
  ### schema rendering (self-discovery)
  ###

  defp render_schema do
    "Editable settings (setting - accepted values - current):\n" <>
      Enum.map_join(schema(), "\n", fn {name, desc, _} ->
        "• #{name} - #{desc} - current: #{current(name)}"
      end) <>
      "\n\nNot editable here: secrets/tokens (${ENV} refs, set by the user), agent " <>
      "definitions (manage_agent), bots (manage_channel), MCP servers (manage_mcp), " <>
      "plugins (manage_plugin), scheduled tasks (schedule_task)."
  end

  defp current("default_model"), do: Config.default_model_name() || "(none)"
  defp current("default_agent"), do: Config.default_agent_name() || "(none)"
  defp current("language"), do: Config.locale()
  defp current("timezone"), do: Config.default_timezone()

  defp current("telegram.require_mention"),
    do: to_string(Config.telegram()["require_mention"] != false)

  defp current("telegram.enabled"), do: to_string(Config.telegram()["enabled"] != false)

  defp current("secrets.vault_env") do
    case Config.vault_env() do
      [] -> "(none)"
      names -> Enum.join(names, ", ")
    end
  end

  defp current("secrets.expose_env") do
    case Config.expose_env() do
      [] -> "(none)"
      names -> Enum.join(names, ", ")
    end
  end

  defp current("media.tts") do
    case Config.media()["tts"] do
      %{"model" => model} when is_binary(model) -> model
      _ -> "off"
    end
  end

  defp current("media.tts.voice"), do: (Config.media()["tts"] || %{})["voice"] || "(off)"
  defp current("media.audio.model"), do: (Config.media()["audio"] || %{})["model"] || "auto"

  defp current(_), do: "?"
end
