defmodule Pepe.HttpTools do
  @moduledoc """
  Fixed HTTP tools: one named call to one URL that the operator wrote, which an agent can use
  without being able to change anything about it.

  This is the answer to "this agent has to call an API whose credentials I do not want it to
  hold". The URL, the method and the headers (a token as a `${ENV_VAR}` reference) live in the
  config. The agent sees a tool with a name, a description and the handful of parameters the
  operator declared, and nothing else: it never learns the address or the credential, it cannot
  point the call anywhere else, and it cannot add a parameter that was not declared. A public
  agent with no shell can therefore use an internal webhook the same way a person would use a
  button.

  An agent gets one through its ordinary tool list, namespaced the way MCP tools are:
  `http__<name>` is one tool, `http__*` is all of them. Each call still goes through the
  permission gate, so a tool meant to run unattended is also listed in the agent's
  `auto_approve`.

  The address is trusted because the operator wrote it, so it may be an internal one (an n8n on
  the same network, say). Redirects are never followed, which keeps that trust from leaking to
  wherever a server decides to send the call. What comes back is wrapped as untrusted text, and
  the result only withdraws the run's pre-approved tools when the operator says the endpoint
  returns text strangers wrote (`"untrusted": true`).

  Config, under `http_tools` in `config.json`:

      "http_tools": {
        "send_pin": {
          "description": "Send a one-time PIN to the e-mail registered on an account.",
          "url": "https://n8n.example.com/webhook/send-pin",
          "method": "POST",
          "headers": {"Authorization": "Bearer ${N8N_TOKEN}"},
          "params": {
            "email": {"type": "string", "description": "Registered e-mail", "required": true}
          }
        }
      }

  A way of signing in that several calls share is set up once, under a name, and a call says
  `"credential": "name"` instead of carrying the header: see `Pepe.HttpTools.Credential`.

  A header value, and the url, may also point at a vault instead of an environment variable:
  `exec:<command>` or `file:<path>` (see `Pepe.Secrets.Vault`), so a key kept in 1Password
  never has to be copied into the server's environment. The reference is the whole value. A
  vault command only sees the variables named in `secrets.vault_env`. A reference that cannot
  be resolved stops the call: it is never sent half-authenticated.

  `method` is GET (parameters go in the query string) or POST/PUT/PATCH/DELETE (parameters go
  in a JSON body). `params` types are `string`, `integer`, `number` and `boolean`.
  """

  alias Pepe.Config
  alias Pepe.HttpTools.Credential
  alias Pepe.Security.ExternalContent

  @prefix "http__"
  @methods ~w(GET POST PUT PATCH DELETE)
  @types ~w(string integer number boolean)
  @name_format ~r/^[a-z0-9][a-z0-9-]*(_[a-z0-9-]+)*$/
  @max_string 2_000
  @max_output 20_000
  @default_timeout 15_000
  @max_timeout 60_000

  @doc "Is this an HTTP tool name (`http__...`)?"
  @spec http_tool?(term()) :: boolean()
  def http_tool?(name), do: is_binary(name) and String.starts_with?(name, @prefix)

  @doc "The namespaced tool name for a configured one."
  @spec tool_name(String.t()) :: String.t()
  def tool_name(name), do: @prefix <> name

  @doc "Is this a name that can be used for a connection? Lowercase words joined by a single underscore."
  @spec valid_name?(term()) :: boolean()
  def valid_name?(name), do: is_binary(name) and name != "" and Regex.match?(@name_format, name)

  @doc """
  What to tell whoever just saved a connection when a header's reference, or its credential,
  cannot be resolved right now, or `""` when all of them can. Said at save time so a missing
  token or a locked vault is found by the person (or agent) setting it up, not by the first
  customer whose request fails. Names the header, never what it points at.
  """
  @spec credential_warning(map()) :: String.t()
  def credential_warning(definition) do
    headers =
      for {key, value} <- definition["headers"] || %{}, blank?(Config.interpolate(value)), do: "the #{key} header"

    case Enum.sort(headers) ++ unresolved_credential(definition["credential"]) do
      [] -> ""
      what -> unresolved_warning(Enum.join(what, ", "))
    end
  end

  @doc "The same warning for a shared credential on its own."
  @spec unresolved_warning(String.t()) :: String.t()
  def unresolved_warning(what) do
    "\nWARNING: saved, but it will not work yet: #{what} could not be resolved. For ${ENV_VAR}, the variable " <>
      "is not set on this server. To take a key from a vault instead, make the whole value a reference such as " <>
      "exec:op read 'op://Vault/item/field', and name the variable the vault needs (OP_SERVICE_ACCOUNT_TOKEN " <>
      "for 1Password) in secrets.vault_env (config_set)."
  end

  defp unresolved_credential(nil), do: []

  defp unresolved_credential(name) do
    case Credential.header(Credential.all()[name] || %{}) do
      {:ok, _} -> []
      :error -> ["the credential #{name}"]
    end
  end

  @doc """
  One parameter written on a single line, the way the terminal and the dashboard take it:
  `NAME:TYPE[:required][:DESCRIPTION]`. The description is last, so it may hold colons.
  Returns `{name, definition}`, or nil for a line that has no type.
  """
  @spec parse_param(String.t()) :: {String.t(), map()} | nil
  def parse_param(line) do
    case line |> String.trim() |> String.split(":", parts: 4) do
      [key, type | rest] when key != "" -> {String.trim(key), param_definition(String.trim(type), rest)}
      _ -> nil
    end
  end

  defp param_definition(type, ["required", description]),
    do: %{"type" => type, "required" => true, "description" => String.trim(description)}

  defp param_definition(type, ["required"]), do: %{"type" => type, "required" => true}
  defp param_definition(type, [description | _]) when description != "", do: %{"type" => type, "description" => String.trim(description)}
  defp param_definition(type, _), do: %{"type" => type}

  @doc "The inverse of `parse_param/1`, for putting a saved parameter back in a form."
  @spec format_param({String.t(), map()}) :: String.t()
  def format_param({key, def}) do
    [key, def["type"]]
    |> Kernel.++(if def["required"] == true, do: ["required"], else: [])
    |> Kernel.++(if is_binary(def["description"]), do: [def["description"]], else: [])
    |> Enum.join(":")
  end

  @doc "Configured connections as `%{name => map}`."
  @spec all() :: map()
  def all, do: Config.http_tools()

  @doc """
  Apply a partial change to a saved call and save it, in one step that nothing else can slip
  into: the call is read, merged and written inside the serialized config write, so two edits
  at once never undo each other. Returns `{:ok, definition}` or `{:error, reason}`, and a
  refused change saves nothing. See `merge/2` for what each field does.
  """
  @spec update(String.t(), map()) :: {:ok, map()} | {:error, String.t()}
  def update(name, changes) when is_map(changes) do
    result =
      Config.update_cas(fn config ->
        with {:ok, current} <- fetch_call(config, name),
             definition = merge(current, changes),
             :ok <- validate(name, definition) do
          {:ok, put_in(config, ["http_tools", name], definition)}
        end
      end)

    with {:ok, config} <- result, do: {:ok, config["http_tools"][name]}
  end

  defp fetch_call(config, name) do
    case get_in(config, ["http_tools", name]) do
      nil -> {:error, "no HTTP tool named #{name}; use add to create it"}
      current -> {:ok, current}
    end
  end

  @doc """
  Apply a partial change to a call definition: only what is in `changes` moves, the rest stays.
  `headers` are merged into the current ones (a name matches whatever its capitalisation),
  `remove_headers` (names) drops some, `params` replaces the whole set, and an empty
  `credential` signs it out. Returns the new definition, unchecked: `validate/2` it before
  saving, or let `update/2` do both.
  """
  @spec merge(map(), map()) :: map()
  def merge(current, changes) when is_map(current) and is_map(changes) do
    given = Map.get(changes, "headers") || %{}
    drop = (List.wrap(changes["remove_headers"]) ++ Map.keys(given)) |> Enum.map(&String.downcase(to_string(&1)))

    headers =
      current
      |> Map.get("headers", %{})
      |> Enum.reject(fn {key, _} -> String.downcase(key) in drop end)
      |> Map.new()
      |> Map.merge(given)

    changes
    |> Map.drop(["headers", "remove_headers"])
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Enum.reduce(current, fn
      {"credential", ""}, acc -> Map.delete(acc, "credential")
      {key, value}, acc -> Map.put(acc, key, value)
    end)
    |> Map.put("headers", headers)
  end

  @doc """
  Check a connection definition before it is saved. Returns `:ok` or `{:error, reason}` with a
  sentence fit to show whoever typed it.
  """
  @spec validate(String.t(), map()) :: :ok | {:error, String.t()}
  def validate(name, map) when is_map(map) do
    cond do
      not valid_name?(name) ->
        {:error, "the name must be lowercase words joined by one underscore, like send_pin"}

      not (is_binary(map["url"]) and String.match?(map["url"], ~r{^(https?://|\$\{|exec:|file:)})) ->
        {:error, "needs a url starting with http:// or https://"}

      method(map) not in @methods ->
        {:error, "the method must be one of #{Enum.join(@methods, ", ")}"}

      not is_binary(map["description"]) or String.trim(map["description"]) == "" ->
        {:error, "needs a description, it is what the agent reads to decide when to use it"}

      true ->
        with :ok <- validate_credential(map["credential"]), do: validate_params(map["params"] || %{})
    end
  end

  def validate(_name, _map), do: {:error, "the definition must be an object"}

  defp validate_credential(nil), do: :ok

  defp validate_credential(name) do
    if Map.has_key?(Credential.all(), name), do: :ok, else: {:error, "there is no credential named #{name}; create it first"}
  end

  defp validate_params(params) when is_map(params) do
    Enum.find_value(params, :ok, fn {key, def} ->
      cond do
        not valid_param_name?(key) -> {:error, "parameter #{inspect(key)} needs a simple name, like email or user_id"}
        not is_map(def) -> {:error, "parameter #{key} must be an object with a type"}
        def["type"] not in @types -> {:error, "parameter #{key} needs a type: #{Enum.join(@types, ", ")}"}
        true -> nil
      end
    end)
  end

  defp validate_params(_), do: {:error, "params must be an object"}

  defp valid_param_name?(key), do: is_binary(key) and Regex.match?(~r/^[a-zA-Z][a-zA-Z0-9_]*$/, key)

  defp method(map), do: String.upcase(to_string(map["method"] || "POST"))

  @doc """
  Specs for the HTTP tools an agent's tool list names, in the shape the model is offered.
  A name that matches no connection is skipped, like any tool the agent no longer has.
  """
  @spec specs_for(list()) :: [map()]
  def specs_for(names) when is_list(names) do
    names
    |> Enum.filter(&http_tool?/1)
    |> Enum.flat_map(&expand/1)
    |> Enum.uniq_by(&get_in(&1, ["function", "name"]))
  end

  def specs_for(_), do: []

  defp expand(@prefix <> "*"), do: all() |> Enum.sort() |> Enum.map(fn {name, cfg} -> spec(name, cfg) end)

  defp expand(@prefix <> name) do
    case all()[name] do
      nil -> []
      cfg -> [spec(name, cfg)]
    end
  end

  defp spec(name, cfg) do
    params = cfg["params"] || %{}

    %{
      "type" => "function",
      "function" => %{
        "name" => tool_name(name),
        "description" => cfg["description"],
        "parameters" => %{
          "type" => "object",
          "properties" => Map.new(params, fn {key, def} -> {key, property(def)} end),
          "required" => params |> Enum.filter(fn {_k, d} -> d["required"] == true end) |> Enum.map(&elem(&1, 0)) |> Enum.sort(),
          "additionalProperties" => false
        }
      }
    }
  end

  defp property(def) do
    base = %{"type" => def["type"]}
    if is_binary(def["description"]), do: Map.put(base, "description", def["description"]), else: base
  end

  @doc "Does what this tool returns count as text a stranger wrote (`untrusted: true`)?"
  @spec outside_content?(String.t()) :: boolean()
  def outside_content?(@prefix <> name), do: all()[name]["untrusted"] == true
  def outside_content?(_), do: false

  @doc """
  Make the call. Returns `{:ok, text}` (the status and the answer, whatever the status was, since
  "wrong PIN" often arrives as a 4xx and the agent needs to read it) or `{:error, reason}` for
  anything that stopped the call from happening: an unknown connection, arguments that do not
  match the declaration, no connection. The reason never contains the address or a header.
  """
  @spec call(String.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def call(@prefix <> name = tool, args) when is_map(args) do
    with {:ok, cfg} <- fetch(name),
         {:ok, clean} <- check_args(cfg["params"] || %{}, args),
         {:ok, response} <- request(cfg, clean) do
      {:ok, ExternalContent.mark_untrusted("http:#{tool}", render(response))}
    end
  end

  def call(_tool, _args), do: {:error, "the arguments must be an object"}

  defp fetch(name) do
    case all()[name] do
      nil -> {:error, "no such connection"}
      cfg -> {:ok, cfg}
    end
  end

  # Only what was declared, only the declared type, nothing missing. An agent that sends an
  # extra field is not trusted to have meant it: the call is refused and says why.
  defp check_args(params, args) do
    extra = Map.keys(args) -- Map.keys(params)

    missing =
      for {key, def} <- params, def["required"] == true, blank?(args[key]), do: key

    cond do
      extra != [] -> {:error, "unknown parameter: #{Enum.join(Enum.sort(extra), ", ")}"}
      missing != [] -> {:error, "missing parameter: #{Enum.join(Enum.sort(missing), ", ")}"}
      true -> coerce(params, args)
    end
  end

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false

  defp coerce(params, args) do
    Enum.reduce_while(args, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case typed(params[key]["type"], value) do
        {:ok, v} -> {:cont, {:ok, Map.put(acc, key, v)}}
        :error -> {:halt, {:error, "parameter #{key} must be a #{params[key]["type"]}"}}
      end
    end)
  end

  defp typed("string", v) when is_binary(v) and byte_size(v) <= @max_string, do: {:ok, v}
  defp typed("integer", v) when is_integer(v), do: {:ok, v}
  defp typed("number", v) when is_number(v), do: {:ok, v}
  defp typed("boolean", v) when is_boolean(v), do: {:ok, v}
  defp typed(_, _), do: :error

  defp request(cfg, args) do
    with {:ok, url} <- resolve("the url", cfg["url"]),
         {:ok, headers} <- headers(cfg) do
      send_request(cfg, url, headers, args)
    end
  end

  # A vault that is locked or a variable that is not set resolves to nothing. Calling anyway
  # would reach the endpoint without its credential and come back as a puzzling 401, so the
  # call stops here and says which piece is missing, never what it was supposed to hold.
  defp resolve(what, value) do
    case Config.interpolate(value) do
      resolved when is_binary(resolved) and resolved != "" ->
        {:ok, resolved}

      _ ->
        {:error,
         "#{what} could not be resolved: the environment variable is not set, or the vault command failed " <>
           "(it only sees the variables named in secrets.vault_env)"}
    end
  end

  defp headers(cfg) do
    with {:ok, own} <- own_headers(cfg), do: sign(own, cfg["credential"])
  end

  defp own_headers(cfg) do
    Enum.reduce_while(cfg["headers"] || %{}, {:ok, []}, fn {key, value}, {:ok, acc} ->
      case resolve("the #{key} header", value) do
        {:ok, resolved} -> {:cont, {:ok, [{key, resolved} | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  defp sign(headers, nil), do: {:ok, headers}

  # The credential wins over a header of the same name typed on the call: it is the one place
  # somebody changes when the key rotates.
  defp sign(headers, name) do
    case Credential.header(Credential.all()[name] || %{}) do
      {:ok, {key, value}} ->
        {:ok, [{key, value} | Enum.reject(headers, fn {k, _} -> String.downcase(k) == String.downcase(key) end)]}

      :error ->
        {:error,
         "the credential #{name} could not be resolved: it is missing, its environment variable is not set, " <>
           "or the vault command failed (it only sees the variables named in secrets.vault_env)"}
    end
  end

  defp send_request(cfg, url, headers, args) do
    method = method(cfg)

    opts =
      [
        method: method |> String.downcase() |> String.to_existing_atom(),
        url: url,
        headers: headers,
        redirect: false,
        retry: false,
        receive_timeout: timeout(cfg)
      ] ++ payload(method, args)

    case Req.request(opts) do
      {:ok, response} -> {:ok, response}
      {:error, %{reason: reason}} when is_atom(reason) -> {:error, "the call failed (#{reason})"}
      {:error, _} -> {:error, "the call failed"}
    end
  end

  defp payload("GET", args), do: [params: Enum.to_list(args)]
  defp payload(_method, args), do: [json: args]

  defp timeout(cfg) do
    case cfg["timeout_ms"] do
      ms when is_integer(ms) and ms > 0 -> min(ms, @max_timeout)
      _ -> @default_timeout
    end
  end

  defp render(%{status: status, body: body}) do
    text = body |> body_text() |> truncate()
    "HTTP #{status}\n#{text}"
  end

  defp body_text(body) when is_binary(body), do: body
  defp body_text(body), do: Jason.encode!(body)

  defp truncate(text) when byte_size(text) > @max_output, do: binary_part(text, 0, @max_output) <> "\n[truncated]"
  defp truncate(text), do: text
end
