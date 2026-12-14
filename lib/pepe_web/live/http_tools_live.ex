defmodule PepeWeb.HttpToolsLive do
  @moduledoc """
  HTTP calls section: fixed HTTP tools an agent can use without seeing the address or the token.
  """
  use PepeWeb, :live_view
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI
  import PepeWeb.DashData

  alias Ecto.Changeset
  alias Pepe.Config
  alias Pepe.HttpTools
  alias Pepe.HttpTools.Credential

  @methods ~w(POST GET PUT PATCH DELETE)

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Pepe: HTTP",
       scope: params["scope"] || "all",
       projects: Config.project_slugs(),
       new_project: false,
       tools: Config.http_tools(),
       edit_tool: nil,
       submitted?: false,
       form: blank_form(),
       credentials: Credential.all(),
       edit_credential: nil,
       credential_form: credential_form(%{"type" => "basic"}),
       credential_error: nil
     )}
  end

  defp tool_changeset(attrs) do
    types = %{
      name: :string,
      url: :string,
      method: :string,
      description: :string,
      headers: :string,
      credential: :string,
      params: :string,
      untrusted: :boolean
    }

    {%{}, types}
    |> Changeset.cast(attrs, Map.keys(types))
    |> Changeset.validate_required([:name, :url, :description])
    |> validate_definition()
  end

  # The same rules as the terminal and the conversation, so a definition that saves here
  # saves there: one place decides what a good one looks like.
  defp validate_definition(%{valid?: false} = changeset), do: changeset

  defp validate_definition(changeset) do
    case HttpTools.validate(field(changeset, :name), definition(changeset)) do
      :ok -> changeset
      {:error, reason} -> Changeset.add_error(changeset, :name, reason)
    end
  end

  defp field(changeset, key), do: changeset |> Changeset.get_field(key) |> to_string() |> String.trim()

  defp definition(changeset) do
    %{
      "url" => field(changeset, :url),
      "method" => Changeset.get_field(changeset, :method) || "POST",
      "description" => field(changeset, :description),
      "headers" => parse_headers(Changeset.get_field(changeset, :headers)),
      "params" => parse_params(Changeset.get_field(changeset, :params))
    }
    |> put_untrusted(Changeset.get_field(changeset, :untrusted))
    |> put_credential(Changeset.get_field(changeset, :credential))
  end

  defp put_credential(map, name) when is_binary(name) and name != "", do: Map.put(map, "credential", name)
  defp put_credential(map, _), do: map

  defp put_untrusted(map, true), do: Map.put(map, "untrusted", true)
  defp put_untrusted(map, _), do: map

  defp tool_form(attrs), do: to_form(tool_changeset(attrs), as: :tool)

  defp blank_form, do: tool_form(%{"method" => "POST"})

  defp credential_form(attrs), do: to_form(attrs, as: :credential)

  # A saved value never goes back to the browser unless it is a reference: a password typed in
  # as it is stays on the server, and an empty box keeps it.
  defp editable(name, credential) do
    for {key, value} <- credential, into: %{"name" => name} do
      {key, if(key in ~w(password token value) and not reference?(value), do: "", else: value)}
    end
  end

  defp reference?(value), do: String.starts_with?(value, ["${", "exec:", "file:"])

  defp type_options,
    do: [
      {gettext("Username and password"), "basic"},
      {gettext("Token (Bearer)"), "bearer"},
      {gettext("A header of the API's own"), "header"}
    ]

  defp credential_options(credentials),
    do: [{gettext("None"), ""}] ++ Enum.map(Enum.sort(credentials), fn {name, _} -> {name, name} end)

  defp field_label("username"), do: gettext("Username")
  defp field_label("password"), do: gettext("Password")
  defp field_label("token"), do: gettext("Token")
  defp field_label("header"), do: gettext("Header name")
  defp field_label("value"), do: gettext("Header value")

  defp type_label(type), do: type_options() |> Enum.find_value(type, fn {label, t} -> t == type && label end)

  # "Key: value" per line, split on the first colon only.
  defp parse_headers(text) do
    (text || "")
    |> String.split("\n")
    |> Enum.flat_map(fn line ->
      case String.split(line, ":", parts: 2) do
        [key, value] when key != "" -> [{String.trim(key), String.trim(value)}]
        _ -> []
      end
    end)
    |> Enum.into(%{})
  end

  defp unparse_headers(headers) when is_map(headers), do: Enum.map_join(headers, "\n", fn {k, v} -> "#{k}: #{v}" end)
  defp unparse_headers(_), do: ""

  defp parse_params(text) do
    (text || "")
    |> String.split("\n", trim: true)
    |> Enum.flat_map(&List.wrap(HttpTools.parse_param(&1)))
    |> Enum.into(%{})
  end

  defp unparse_params(params) when is_map(params), do: params |> Enum.sort() |> Enum.map_join("\n", &HttpTools.format_param/1)
  defp unparse_params(_), do: ""

  defp edit_attrs(name, cfg) do
    %{
      "name" => name,
      "url" => cfg["url"],
      "method" => cfg["method"] || "POST",
      "description" => cfg["description"],
      "headers" => unparse_headers(cfg["headers"]),
      "credential" => cfg["credential"],
      "params" => unparse_params(cfg["params"]),
      "untrusted" => cfg["untrusted"] == true
    }
  end

  defp docs_url(page) do
    lang =
      case Gettext.get_locale(Pepe.Gettext) do
        "pt_BR" -> "pt-br"
        "pt_PT" -> "pt-pt"
        "es" -> "es"
        _ -> "en"
      end

    "https://pepe-agent.com/#{lang}/docs/#{page}/"
  end

  # Only the host: a webhook path is often the secret itself, and the card is on a screen.
  defp host(url) do
    case URI.parse(to_string(url)) do
      %URI{host: host} when is_binary(host) -> host
      _ -> url
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} />
    <div class={shell_cls()}>
      <.sidebar active="http" scope={@scope} projects={@projects} new_project={@new_project} />
      <main class="flex min-w-0 flex-1 flex-col">
        <.view_header active="http"
          icon="🔌"
          title={gettext("HTTP calls")}
          desc={gettext("Lets an agent call one address that you chose, such as a webhook, without ever seeing the address or the key. The agent only fills in the fields you allow.")}
        >
          <.link href={docs_url("http-tools")} target="_blank" rel="noopener" class={btn_ghost()}>{gettext("HTTP calls docs ↗")}</.link>
          <button :if={!@edit_tool and !@edit_credential} phx-click="credential_new" class={btn_ghost()}>{gettext("+ New credential")}</button>
          <button :if={!@edit_tool and !@edit_credential} phx-click="tool_new" class={btn()}>{gettext("+ New call")}</button>
          <button :if={@edit_tool} phx-click="tool_cancel" class={btn_ghost()}>&larr; {gettext("Back to calls")}</button>
        </.view_header>
        <div class="page-body flex-1 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <div :if={!@edit_tool and !@edit_credential} class="space-y-3">
          <div :for={{name, cfg} <- Enum.sort(@tools)} class={card()}>
            <div class="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <span class="font-medium">{name}</span>
              <div class="flex shrink-0 flex-wrap gap-1 text-sm">
                <button phx-click="tool_edit" phx-value-name={name} class={btn_ghost()}>{gettext("Edit")}</button>
                <button phx-click="tool_remove" phx-value-name={name} data-confirm={gettext("Remove the HTTP call %{name}?", name: name)} class={[btn_ghost(), "text-red-400 hover:text-red-300"]}>✕</button>
              </div>
            </div>
            <p class="mt-2 text-sm text-zinc-400">{cfg["description"]}</p>
            <.meta_list class="mt-4">
              <:item label={gettext("Call")} mono>{cfg["method"] || "POST"} {host(cfg["url"])}</:item>
              <:item label={gettext("Fields the agent fills in")} mono>
                {(cfg["params"] || %{}) |> Map.keys() |> Enum.sort() |> Enum.join(", ")}
              </:item>
              <:item label={gettext("Name for the agent")} mono>http__{name}</:item>
            </.meta_list>
            <p :if={cfg["credential"]} class="mt-2 inline-flex items-center gap-1.5 text-sm text-zinc-500">
              <.icon name="hero-key" class="size-4" /> {gettext("Signs in with %{name}", name: cfg["credential"])}
            </p>
            <p :if={!cfg["credential"] and map_size(cfg["headers"] || %{}) > 0} class="mt-2 inline-flex items-center gap-1.5 text-sm text-zinc-500">
              <.icon name="hero-key" class="size-4" /> {gettext("Sends a key in a header")}
            </p>
          </div>
          <.empty_state :if={@tools == %{}}>{gettext("No HTTP calls yet. Add one with “+ New call”.")}</.empty_state>

          <h2 :if={@credentials != %{}} class="pt-6 text-sm font-semibold text-zinc-300">{gettext("Credentials")}</h2>
          <div :for={{name, c} <- Enum.sort(@credentials)} class={card()}>
            <div class="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <span class="font-medium">{name} <span class="text-sm font-normal text-zinc-500">{type_label(c["type"])}</span></span>
              <div class="flex shrink-0 flex-wrap gap-1 text-sm">
                <button phx-click="credential_edit" phx-value-name={name} class={btn_ghost()}>{gettext("Edit")}</button>
                <button phx-click="credential_remove" phx-value-name={name} data-confirm={gettext("Remove the credential %{name}?", name: name)} class={[btn_ghost(), "text-red-400 hover:text-red-300"]}>✕</button>
              </div>
            </div>
          </div>
          </div>

          <div :if={@edit_credential} class="max-w-3xl">
          <.form id="credential-form" for={@credential_form} phx-submit="credential_save" phx-change="credential_change" class="space-y-4">
            <div class="text-lg font-semibold">
              {if @edit_credential[:name], do: gettext("Edit %{name}", name: @edit_credential[:name]), else: gettext("+ New credential")}
            </div>
            <div :if={@credential_error} class="rounded-lg border border-red-900/60 bg-red-950/30 px-3.5 py-2.5 text-sm text-red-300">
              {@credential_error}
            </div>
            <.form_section title={gettext("How to sign in")}>
              <div>
                <.input field={@credential_form[:name]} label={gettext("Name")} placeholder="n8n" readonly={@edit_credential[:name] != nil} />
                <p class={hlp()}>{gettext("Calls refer to it by this name, so one change here reaches all of them.")}</p>
              </div>
              <.input field={@credential_form[:type]} type="select" label={gettext("Type")} options={type_options()} />
              <.input
                :for={f <- Credential.fields(@credential_form[:type].value)}
                field={@credential_form[String.to_existing_atom(f)]}
                label={field_label(f)}
                class={[fld(), "font-mono"]}
                autocomplete="off"
              />
              <p class={hlp()}>{gettext("Write the value, ${ENV_VAR}, or where it is kept: exec:op read 'op://Vault/item/field' runs a command that prints it.")}</p>
              <p :if={@edit_credential[:name]} class={hlp()}>{gettext("A box left empty keeps the value already saved.")}</p>
            </.form_section>
            <div class="flex gap-2 pt-1">
              <button type="submit" class={btn()}>{gettext("Save")}</button>
              <button type="button" phx-click="credential_cancel" class={btn_ghost()}>{gettext("Cancel")}</button>
            </div>
          </.form>
          </div>

          <div :if={@edit_tool} class="max-w-3xl">
          <.form id="http-form" for={@form} phx-submit="tool_save" phx-change="tool_change" class="space-y-4">
            <div class="text-lg font-semibold">
              {if @edit_tool[:name], do: gettext("Edit %{name}", name: @edit_tool[:name]), else: gettext("+ New HTTP call")}
            </div>
            <div :if={@submitted? && @form.errors != []} class="rounded-lg border border-red-900/60 bg-red-950/30 px-3.5 py-2.5 text-sm text-red-300">
              {gettext("Please fix the errors below.")}
            </div>

            <.form_section title={gettext("The call")}>
              <div>
                <.input field={@form[:name]} label={gettext("Name")} placeholder="send_pin" />
                <p class={hlp()}>{gettext("Lowercase letters, numbers and underscores. The agent uses it as http__ followed by this name.")}</p>
                <p :if={@edit_tool[:name]} class={hlp()}>{gettext("Renaming saves a new copy and deletes the old one. Update the agents that used the old name.")}</p>
              </div>
              <.input field={@form[:description]} type="textarea" label={gettext("What it does")} placeholder={gettext("Sends a one-time code to the e-mail registered on an account.")} />
              <p class={hlp()}>{gettext("The agent reads this to decide when to use the call.")}</p>
              <div class="grid grid-cols-1 gap-4 sm:grid-cols-4">
                <.input field={@form[:method]} type="select" label={gettext("Method")} options={methods()} />
                <div class="sm:col-span-3">
                  <.input field={@form[:url]} label={gettext("Address")} class={[fld(), "font-mono"]} placeholder="https://n8n.example.com/webhook/send-pin" />
                </div>
              </div>
            </.form_section>

            <.form_section title={gettext("Key")}>
              <div>
                <.input field={@form[:credential]} type="select" label={gettext("Credential")} options={credential_options(@credentials)} />
                <p class={hlp()}>{gettext("Set up a username and password, or a token, once with “+ New credential” and pick it here.")}</p>
              </div>
              <div>
                <.input field={@form[:headers]} type="textarea" label={gettext("Headers")} class={[fld(), "font-mono"]} placeholder={"Authorization: Bearer ${N8N_TOKEN}"} />
                <p class={hlp()}>{gettext("One per line, as Name: value. Write keys as ${ENV_VAR} so they stay out of the settings file.")}</p>
              </div>
            </.form_section>

            <.form_section title={gettext("Fields the agent fills in")}>
              <div>
                <.input field={@form[:params]} type="textarea" label={gettext("Fields")} class={[fld(), "font-mono"]} placeholder={"email:string:required:Registered e-mail"} />
                <p class={hlp()}>{gettext("One per line, as name:type, with required and a short description after it if you want. Types: string, integer, number, boolean. The agent cannot send anything else.")}</p>
              </div>
              <.input field={@form[:untrusted]} type="checkbox" label={gettext("The answer may contain text written by strangers")} />
              <p class={hlp()}>{gettext("Turn this on when the answer can carry what customers typed. The agent then asks before using its other pre-approved tools.")}</p>
            </.form_section>

            <div class="flex gap-2 pt-1">
              <button type="submit" class={btn()}>{gettext("Save")}</button>
              <button type="button" phx-click="tool_cancel" class={btn_ghost()}>{gettext("Cancel")}</button>
            </div>
          </.form>
          </div>
        </div>
      </main>
    </div>
    """
  end

  defp methods, do: Enum.map(@methods, &{&1, &1})

  @impl true
  def handle_event("tool_new", _p, socket),
    do: {:noreply, assign(socket, edit_tool: %{}, submitted?: false, form: blank_form())}

  def handle_event("tool_edit", %{"name" => name}, socket) do
    case socket.assigns.tools[name] do
      nil -> {:noreply, socket}
      cfg -> {:noreply, assign(socket, edit_tool: %{name: name}, submitted?: false, form: tool_form(edit_attrs(name, cfg)))}
    end
  end

  def handle_event("tool_cancel", _p, socket),
    do: {:noreply, assign(socket, edit_tool: nil, submitted?: false)}

  def handle_event("tool_change", %{"tool" => p}, socket),
    do: {:noreply, assign(socket, form: to_form(%{tool_changeset(p) | action: :validate}, as: :tool))}

  def handle_event("tool_save", %{"tool" => p}, socket) do
    cs = tool_changeset(p)

    if cs.valid? do
      {:noreply, save(socket, cs)}
    else
      {:noreply, assign(socket, submitted?: true, form: to_form(%{cs | action: :validate}, as: :tool))}
    end
  end

  def handle_event("tool_remove", %{"name" => name}, socket) do
    Config.delete_http_tool(name)
    {:noreply, assign(socket, tools: Config.http_tools())}
  end

  def handle_event("credential_new", _p, socket) do
    {:noreply, assign(socket, edit_credential: %{}, credential_error: nil, credential_form: credential_form(%{"type" => "basic"}))}
  end

  def handle_event("credential_edit", %{"name" => name}, socket) do
    case socket.assigns.credentials[name] do
      nil ->
        {:noreply, socket}

      c ->
        {:noreply,
         assign(socket, edit_credential: %{name: name}, credential_error: nil, credential_form: credential_form(editable(name, c)))}
    end
  end

  def handle_event("credential_cancel", _p, socket), do: {:noreply, assign(socket, edit_credential: nil)}

  def handle_event("credential_change", %{"credential" => p}, socket),
    do: {:noreply, assign(socket, credential_form: credential_form(p))}

  def handle_event("credential_save", %{"credential" => p}, socket) do
    original = socket.assigns.edit_credential[:name]
    name = original || String.trim(p["name"] || "")
    kept = if original, do: socket.assigns.credentials[original] || %{}, else: %{}
    typed = Map.reject(p, fn {_k, v} -> String.trim(v) == "" end)
    credential = kept |> Map.merge(typed) |> Credential.normalize()

    cond do
      is_nil(original) and Map.has_key?(socket.assigns.credentials, name) ->
        {:noreply, credential_failed(socket, p, gettext("There is already a credential with this name."))}

      (result = Credential.validate(name, credential)) != :ok ->
        {:noreply, credential_failed(socket, p, elem(result, 1))}

      true ->
        Config.put_http_credential(name, credential)

        {:noreply,
         socket
         |> assign(credentials: Credential.all(), edit_credential: nil)
         |> put_flash(:info, gettext("Credential %{name} saved.", name: name))}
    end
  end

  def handle_event("credential_remove", %{"name" => name}, socket) do
    case Credential.used_by(name) do
      [] ->
        Config.delete_http_credential(name)
        {:noreply, assign(socket, credentials: Credential.all())}

      calls ->
        list = Enum.join(Enum.sort(calls), ", ")
        {:noreply, put_flash(socket, :error, gettext("Still used by %{calls}. Change those calls first.", calls: list))}
    end
  end

  def handle_event("set_scope", params, socket), do: {:noreply, set_scope(socket, params, "/http")}

  def handle_event("toggle_new_project", _p, socket),
    do: {:noreply, assign(socket, new_project: !socket.assigns.new_project)}

  def handle_event("project_add", params, socket), do: {:noreply, add_project(socket, params)}

  defp credential_failed(socket, params, message),
    do: assign(socket, credential_error: message, credential_form: credential_form(params))

  defp save(socket, cs) do
    original = socket.assigns.edit_tool[:name]
    name = field(cs, :name)

    # Settings the form has no box for (a timeout set from the terminal) survive an edit.
    kept = Map.take(socket.assigns.tools[original] || %{}, ["timeout_ms"])

    if original && original != name, do: Config.delete_http_tool(original)
    Config.put_http_tool(name, Map.merge(kept, definition(cs)))

    socket
    |> assign(tools: Config.http_tools(), edit_tool: nil, submitted?: false)
    |> put_flash(:info, gettext("HTTP call %{name} saved. Give an agent http__%{name} to use it.", name: name))
  end
end
