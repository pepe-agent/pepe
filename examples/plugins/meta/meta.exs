# Meta channels: Instagram and Facebook Messenger, direct messages and comments.
#
# Two providers over one set of rules. Instagram uses the "Instagram API with Instagram Login"
# (graph.instagram.com); Messenger uses the Messenger Platform with a Page access token
# (graph.facebook.com). Both sign their webhooks the way WhatsApp Cloud does.
#
# A conversation's address says what it is:
#
#     dm:<account>:<user>                a direct message
#     comment:<account>:<comment>:<user> a comment on a post or reel
#
# The agent acts by ending its reply with a directive the customer never sees:
#
#     [[META_HANDOFF]]   a person takes this customer: say `message:`, then stay quiet
#     [[META_PRIVATE]]   on a comment, also send `message:` privately
#     [[META_SKIP]]      say nothing (spam, a bare emoji)
#
# When a person answers from the Instagram or Page inbox, the agent stays quiet with that
# customer for a while. It learns of it from the echo Meta sends, told apart from its own
# messages by what it remembers having sent.
defmodule Pepe.Plugins.Meta do
  @moduledoc false

  alias Pepe.Config
  alias Pepe.Webhooks.Media
  alias Pepe.Webhooks.Media.Download

  require Logger

  # Instagram's own limit for a message, in bytes. Applied to Messenger too, where it is safe.
  @max_bytes 1000

  @default_pause_hours 12

  # How long a message the agent sent is remembered, so its echo is not read as a person's.
  @sent_ttl 15 * 60

  # A private reply to a comment goes out before its recipient is known.
  @unknown_ttl 60

  # Meta allows one private reply per comment, within seven days of it.
  @private_ttl 7 * 24 * 60 * 60

  @id ~r/\A[A-Za-z0-9_-]{1,200}\z/

  @media_hosts ~w(fbsbx.com fbcdn.net cdninstagram.com facebook.com instagram.com)

  @comment_modes ~w(off public private)

  # The form follows Pepe's language (the manifest's "i18n" texts, "<key>_label" and
  # "<key>_hint"). A Pepe that cannot translate a plugin yet shows the English given here.
  def translated(fields, prefix \\ "") do
    if function_exported?(Pepe.Plugins, :text, 3),
      do: Enum.map(fields, &translate(&1, prefix)),
      else: fields
  end

  defp translate(%{"key" => key} = field, prefix) do
    field
    |> Map.put("label", Pepe.Plugins.text("meta", prefix <> key <> "_label", field["label"]))
    |> Map.put("hint", Pepe.Plugins.text("meta", prefix <> key <> "_hint", field["hint"]))
  end

  def common_schema do
    [
      %{
        "key" => "app_secret",
        "label" => "App secret",
        "type" => "secret",
        "hint" => "Signs every delivery; without it everything is refused. Write it as ${ENV_VAR}"
      },
      %{
        "key" => "verify_token",
        "label" => "Verify token",
        "type" => "text",
        "hint" => "Any word you choose; type the same one in Meta's webhook setup"
      },
      %{
        "key" => "comments",
        "label" => "Comments",
        "type" => "text",
        "hint" => "off (default), public (answer under the comment) or private (answer in a direct message)"
      },
      %{
        "key" => "pause_hours",
        "label" => "Quiet hours after a person",
        "type" => "text",
        "hint" => "How long the agent stays quiet with a customer a person answered or took over (default 12)"
      }
    ]
  end

  # --- webhook -------------------------------------------------------------------------

  def verify(config, params) do
    token = settings(config)["verify_token"]

    if is_binary(token) and token != "" and params["hub.verify_token"] == token and params["hub.challenge"],
      do: {:ok, to_string(params["hub.challenge"])},
      else: :error
  end

  def authenticate(provider, config, raw_body, headers) do
    case Config.interpolate(settings(config)["app_secret"]) do
      secret when is_binary(secret) and secret != "" ->
        expected = "sha256=" <> Base.encode16(:crypto.mac(:hmac, :sha256, secret, raw_body), case: :lower)
        if Plug.Crypto.secure_compare(expected, headers["x-hub-signature-256"] || ""), do: :ok, else: :error

      _ ->
        Pepe.Webhooks.Provider.unsigned_inbound(provider)
    end
  end

  # Runs before parse, with the connection at hand: a person's own answer starts the quiet
  # period, and comments nobody asked for are acknowledged without waking the agent.
  def respond(config, payload) do
    entries = entries(payload)
    Enum.each(entries, &note_people(config, &1))

    if comment_mode(config) == "off" and Enum.all?(entries, &(List.wrap(&1["messaging"]) == [])),
      do: {:reply, 200, "text/plain", "EVENT_RECEIVED"},
      else: :cont
  end

  defp note_people(config, %{"id" => account} = entry) do
    for %{"message" => %{"is_echo" => true} = message, "recipient" => %{"id" => user}} <- List.wrap(entry["messaging"]),
        not ours?(account, to_string(user), message) do
      pause(config, account, user)
    end
  end

  defp note_people(_config, _entry), do: :ok

  # --- parse ---------------------------------------------------------------------------

  def parse(payload, comment) do
    messages =
      Enum.flat_map(entries(payload), fn
        %{"id" => account} = entry ->
          account = to_string(account)

          Enum.flat_map(List.wrap(entry["messaging"]), &direct(account, &1)) ++
            Enum.flat_map(List.wrap(entry["changes"]), &comment_message(account, comment.(&1)))

        _ ->
          []
      end)

    if messages == [], do: :ignore, else: {:ok, messages}
  end

  defp entries(payload), do: payload |> Map.get("entry") |> List.wrap() |> Enum.filter(&is_map/1)

  defp direct(account, %{"sender" => %{"id" => user}, "message" => %{} = message}) do
    user = to_string(user)

    cond do
      message["is_echo"] || message["is_deleted"] || message["is_unsupported"] -> []
      user == account or not valid_id?(user) or not valid_id?(account) -> []
      paused?(account, user) -> []
      true -> incoming(account, user, message)
    end
  end

  defp direct(_account, _event), do: []

  defp incoming(account, user, message) do
    attachments = List.wrap(message["attachments"])
    media = Enum.flat_map(attachments, &media/1)
    text = [present(message["text"]) | Enum.map(attachments, &describe/1)] |> Enum.reject(&is_nil/1) |> Enum.join("\n")

    cond do
      text == "" and media == [] -> []
      true -> [with_media(%{from: "dm:#{account}:#{user}", sender_id: user, text: text, id: to_string(message["mid"] || "")}, media)]
    end
  end

  defp with_media(message, []), do: message
  defp with_media(message, media), do: Map.put(message, :media, media)

  defp media(%{"type" => type, "payload" => %{"url" => url}}) when is_binary(url) do
    case kind(type) do
      nil -> []
      kind -> [%{kind: kind, ref: url, filename: filename(url)}]
    end
  end

  defp media(_), do: []

  defp kind(type) when type in ["image", "audio", "video", "sticker"], do: type
  defp kind("file"), do: "document"
  defp kind(_), do: nil

  # What cannot be downloaded as a file is at least named.
  defp describe(%{"type" => "story_mention", "payload" => %{"url" => url}}), do: "(mentioned you in their story: #{url})"

  defp describe(%{"type" => type, "payload" => %{"url" => url}}) when type in ["share", "ig_post", "ig_reel", "reel", "post", "story"],
    do: "(shared a #{String.replace(type, "ig_", "")}: #{url})"

  defp describe(_), do: nil

  defp filename(url) do
    case URI.parse(url).path do
      path when is_binary(path) -> Path.basename(path)
      _ -> nil
    end
  end

  # `comment` is what each provider reads out of a change: id, author, text and whether it
  # answers another comment. Only new top level comments by somebody else are taken, so a
  # thread of replies, the agent's own included, never turns into a conversation with itself.
  defp comment_message(account, %{id: id, user: user, text: text, reply?: false} = comment)
       when is_binary(text) and text != "" do
    user = to_string(user)

    if user != account and valid_id?(id) and valid_id?(user) and valid_id?(account) do
      who = comment.name || user

      [
        %{
          from: "comment:#{account}:#{id}:#{user}",
          sender_id: user,
          name: comment.name,
          id: id,
          text: "Public comment by #{who} on one of our posts: #{text}"
        }
      ]
    else
      []
    end
  end

  defp comment_message(_account, _comment), do: []

  defp valid_id?(id), do: is_binary(id) and Regex.match?(@id, id)

  def channel_info(%{from: "comment:" <> _}), do: :skip
  def channel_info(message), do: %{kind: :dm, name: message[:name]}

  def fetch_media(config, %{ref: url} = media) when is_binary(url) do
    with :ok <- Media.within_cap(media[:size], config) do
      Download.get(url, hosts: @media_hosts, max_bytes: Media.max_bytes(config))
    end
  end

  def fetch_media(_config, _media), do: {:error, :no_attachment_url}

  # --- sending -------------------------------------------------------------------------

  def deliver(api, config, to, text) do
    {reply, actions} = directives(text)

    with {:ok, token} <- token(api, config) do
      api = Map.put(api, :token, token)

      case String.split(to, ":") do
        ["dm", account, user] -> answer_dm(api, config, account, user, reply, actions)
        ["comment", account, comment, user] -> answer_comment(api, config, account, comment, user, reply, actions)
        _ -> {:error, :unknown_address}
      end
    end
  end

  defp answer_dm(api, config, account, user, reply, actions) do
    cond do
      actions[:skip] ->
        :ok

      # A person answered while the agent was still thinking.
      paused?(account, user) ->
        Logger.info("[#{api.name}] a person has this conversation; reply not sent")
        :ok

      fields = actions[:handoff] ->
        # A customer who was never told is not left waiting in silence.
        with :ok <- send_text(api, account, user, join(reply, fields["message"])),
             do: hand_over(api, config, account, user, fields)

      true ->
        send_text(api, account, user, join(reply, actions[:private] && actions.private["message"]))
    end
  end

  defp answer_comment(api, config, account, comment, user, reply, actions) do
    handoff = actions[:handoff]
    public = join(reply, handoff && handoff["message"])
    private = actions[:private] && present(actions.private["message"])

    result =
      cond do
        actions[:skip] ->
          :ok

        comment_mode(config) == "public" ->
          first_error([reply_publicly(api, account, comment, public), reply_privately(api, account, comment, private)])

        comment_mode(config) == "private" ->
          reply_privately(api, account, comment, join(public, private))

        true ->
          :ok
      end

    if handoff && !actions[:skip] && result == :ok, do: hand_over(api, config, account, user, handoff)
    result
  end

  defp hand_over(api, config, account, user, fields) do
    Logger.info("[#{api.name}] handed #{user} to a person: #{present(fields["reason"]) || "no reason given"}")
    pause(config, account, user)
  end

  defp reply_publicly(_api, _account, _comment, nil), do: :ok

  defp reply_publicly(api, _account, comment, text), do: done(post(api, "/#{comment}/#{api.replies}", %{"message" => text}))

  defp reply_privately(_api, _account, _comment, nil), do: :ok

  defp reply_privately(api, account, comment, text) do
    if Pepe.Store.get(:meta_private, comment) do
      Logger.info("[#{api.name}] comment #{comment} already had its one private reply")
      :ok
    else
      [first | rest] = chunks(text)
      if rest != [], do: Logger.warning("[#{api.name}] private reply cut to one message; Meta allows only one per comment")

      with :ok <- send_one(api, account, %{"comment_id" => comment}, first) do
        Pepe.Store.put(:meta_private, comment, true, ttl: @private_ttl)
      end
    end
  end

  defp send_text(_api, _account, _user, nil), do: :ok

  defp send_text(api, account, user, text) do
    Enum.reduce_while(chunks(text), :ok, fn part, :ok -> send_part(api, account, user, part) end)
  end

  # Looked at before each part: a person may answer while an earlier one is on its way.
  defp send_part(api, account, user, part) do
    if paused?(account, user),
      do: {:halt, :ok},
      else: step(send_one(api, account, %{"id" => user}, part))
  end

  defp step(:ok), do: {:cont, :ok}
  defp step(error), do: {:halt, error}

  # Remembered before sending, since the echo can arrive before the answer to the request, and
  # forgotten if nothing went out. A private reply names a comment, not a person, so for the
  # moment it takes, its text counts for anybody; the answer then says who got it.
  defp send_one(api, account, recipient, text) do
    user = recipient["id"]
    key = sent_key(account, user || :anybody, text)
    Pepe.Store.put(:meta_sent, key, true, ttl: if(user, do: @sent_ttl, else: @unknown_ttl))
    body = Map.merge(api.extra, %{"recipient" => recipient, "message" => %{"text" => text}})

    case post(api, "/me/messages", body) do
      {:ok, reply} ->
        confirm(account, user, text, reply)

      error ->
        Pepe.Store.delete(:meta_sent, key)
        error
    end
  end

  defp confirm(account, user, text, reply) do
    reply = if is_map(reply), do: reply, else: %{}
    if mid = reply["message_id"], do: Pepe.Store.put(:meta_sent, {account, :mid, mid}, true, ttl: @sent_ttl)

    if is_nil(user) and reply["recipient_id"] do
      Pepe.Store.put(:meta_sent, sent_key(account, to_string(reply["recipient_id"]), text), true, ttl: @sent_ttl)
      Pepe.Store.delete(:meta_sent, sent_key(account, :anybody, text))
    end

    :ok
  end

  def typing(api, config, "dm:" <> rest, state) do
    with [_account, user] <- String.split(rest, ":"),
         {:ok, token} <- token(api, config) do
      action = if state == :start, do: "typing_on", else: "typing_off"
      done(post(Map.put(api, :token, token), "/me/messages", %{"recipient" => %{"id" => user}, "sender_action" => action}))
    else
      _ -> :ok
    end
  end

  def typing(_api, _config, _to, _state), do: :ok

  defp token(api, config) do
    case Config.interpolate(settings(config)[api.token_key]) do
      token when is_binary(token) and token != "" -> {:ok, token}
      _ -> {:error, :no_access_token}
    end
  end

  defp post(api, path, body) do
    case Req.post(api.graph <> path, auth: {:bearer, api.token}, json: body, receive_timeout: 15_000) do
      {:ok, %{status: status} = reply} when status in 200..299 -> {:ok, Map.get(reply, :body)}
      {:ok, %{status: status} = reply} -> {:error, {:http, status, Map.get(reply, :body)}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp done({:ok, _}), do: :ok
  defp done(error), do: error

  defp first_error(results), do: Enum.find(results, :ok, &(&1 != :ok))

  @doc false
  # Pieces of at most the limit, in bytes, cut at a space or a line break when there is one.
  def chunks(text) when byte_size(text) <= @max_bytes, do: [text]

  def chunks(text) do
    {head, tail} = take(text, @max_bytes)

    {head, tail} =
      case Regex.run(~r/\A(.*\S)\s+(\S*)\z/s, head) do
        [_, kept, moved] -> {kept, moved <> tail}
        nil -> {head, tail}
      end

    [String.trim(head) | chunks(String.trim_leading(tail))]
  end

  defp take(text, limit, taken \\ "") do
    case String.next_grapheme(text) do
      {grapheme, rest} when byte_size(taken) + byte_size(grapheme) <= limit -> take(rest, limit, taken <> grapheme)
      # One grapheme longer than a whole message is cut between its code points.
      {grapheme, _} when taken == "" and byte_size(grapheme) > limit -> take_points(text, limit, "")
      _ -> {taken, text}
    end
  end

  defp take_points(text, limit, taken) do
    case String.next_codepoint(text) do
      {point, rest} when byte_size(taken) + byte_size(point) <= limit -> take_points(rest, limit, taken <> point)
      _ -> {taken, text}
    end
  end

  # --- directives ----------------------------------------------------------------------

  # Everything from the first directive on is for the channel, so even a malformed one is
  # never shown to a customer.
  defp directives(text) do
    case String.split(text, "[[META_") do
      [reply] ->
        {present(reply), %{}}

      [reply | blocks] ->
        {reply |> String.replace(~r/```[a-z]*\s*\z/, "") |> present(), Enum.reduce(blocks, %{}, &directive/2)}
    end
  end

  defp directive(block, actions) do
    case Regex.run(~r/\A(HANDOFF|PRIVATE|SKIP)\]\](.*)\z/s, block) do
      [_, "HANDOFF", body] -> Map.put(actions, :handoff, fields(body))
      [_, "PRIVATE", body] -> Map.put(actions, :private, fields(body))
      [_, "SKIP", _] -> Map.put(actions, :skip, true)
      nil -> actions
    end
  end

  defp fields(body) do
    {fields, _} =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "```")))
      |> Enum.reduce({%{}, "message"}, fn line, {fields, key} ->
        case Regex.run(~r/\A(message|reason)\s*:\s*(.*)\z/i, line) do
          [_, name, value] -> {append(fields, String.downcase(name), value), String.downcase(name)}
          nil -> {append(fields, key, line), key}
        end
      end)

    fields
  end

  defp append(fields, key, value), do: Map.update(fields, key, value, &String.trim(&1 <> "\n" <> value))

  # --- memory --------------------------------------------------------------------------

  defp ours?(account, user, message) do
    account = to_string(account)
    text = message["text"]

    known?({account, :mid, message["mid"]}) or
      (is_binary(text) and (known?(sent_key(account, user, text)) or known?(sent_key(account, :anybody, text))))
  end

  defp known?(key), do: Pepe.Store.get(:meta_sent, key) == true

  defp sent_key(account, user, text), do: {account, user, :crypto.hash(:sha256, String.trim(text))}

  defp pause(config, account, user),
    do: Pepe.Store.put(:meta_paused, {to_string(account), to_string(user)}, true, ttl: pause_hours(config) * 60 * 60)

  defp paused?(account, user), do: Pepe.Store.get(:meta_paused, {account, user}) == true

  # --- settings ------------------------------------------------------------------------

  defp settings(config), do: config["config"] || %{}

  def comment_mode(config) do
    mode = settings(config)["comments"] |> to_string() |> String.trim() |> String.downcase()
    if mode in @comment_modes, do: mode, else: "off"
  end

  defp pause_hours(config) do
    case Integer.parse(to_string(settings(config)["pause_hours"])) do
      {hours, ""} when hours > 0 -> hours
      _ -> @default_pause_hours
    end
  end

  defp join(a, b) do
    [present(a), present(b)] |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.join("\n\n") |> present()
  end

  defp present(value) when is_binary(value), do: if(String.trim(value) != "", do: String.trim(value))
  defp present(_), do: nil
end

defmodule Pepe.Plugins.Instagram do
  @moduledoc false
  @behaviour Pepe.Webhooks.Provider

  alias Pepe.Plugins.Meta

  @api %{name: "instagram", graph: "https://graph.instagram.com/v27.0", token_key: "access_token", replies: "replies", extra: %{}}

  @impl true
  def name, do: "instagram"

  @impl true
  def label, do: "Instagram (direct messages and comments)"

  @impl true
  def config_schema do
    own = %{
      "key" => "access_token",
      "label" => "Instagram access token",
      "type" => "secret",
      "hint" => "The Instagram user access token of your professional account. Write it as ${ENV_VAR}"
    }

    Meta.translated([own], "ig_") ++ Meta.translated(Meta.common_schema())
  end

  @impl true
  def verify(config, params), do: Meta.verify(config, params)

  @impl true
  def authenticate(config, raw_body, headers), do: Meta.authenticate(name(), config, raw_body, headers)

  @impl true
  def respond(config, payload, _headers), do: Meta.respond(config, payload)

  @impl true
  def parse(payload), do: Meta.parse(payload, &comment/1)

  defp comment(%{"field" => "comments", "value" => %{"id" => id, "from" => %{"id" => user} = from} = value}),
    do: %{id: id, user: user, name: from["username"], text: value["text"], reply?: value["parent_id"] != nil}

  defp comment(_change), do: nil

  @impl true
  def channel_info(_payload, message), do: Meta.channel_info(message)

  @impl true
  def fetch_media(config, media), do: Meta.fetch_media(config, media)

  @impl true
  def deliver(config, to, text), do: Meta.deliver(@api, config, to, text)
end

defmodule Pepe.Plugins.Messenger do
  @moduledoc false
  @behaviour Pepe.Webhooks.Provider

  alias Pepe.Plugins.Meta

  @api %{
    name: "messenger",
    graph: "https://graph.facebook.com/v27.0",
    token_key: "page_access_token",
    replies: "comments",
    extra: %{"messaging_type" => "RESPONSE"}
  }

  @impl true
  def name, do: "messenger"

  @impl true
  def label, do: "Facebook Messenger (messages and Page comments)"

  @impl true
  def config_schema do
    own = %{
      "key" => "page_access_token",
      "label" => "Page access token",
      "type" => "secret",
      "hint" => "The access token of your Facebook Page. Write it as ${ENV_VAR}"
    }

    Meta.translated([own], "") ++ Meta.translated(Meta.common_schema())
  end

  @impl true
  def verify(config, params), do: Meta.verify(config, params)

  @impl true
  def authenticate(config, raw_body, headers), do: Meta.authenticate(name(), config, raw_body, headers)

  @impl true
  def respond(config, payload, _headers), do: Meta.respond(config, payload)

  @impl true
  def parse(payload), do: Meta.parse(payload, &comment/1)

  defp comment(%{"field" => "feed", "value" => %{"item" => "comment", "verb" => "add", "from" => %{"id" => user} = from} = value}) do
    parent = value["parent_id"]
    %{id: value["comment_id"], user: user, name: from["name"], text: value["message"], reply?: parent not in [nil, value["post_id"]]}
  end

  defp comment(_change), do: nil

  @impl true
  def channel_info(_payload, message), do: Meta.channel_info(message)

  @impl true
  def fetch_media(config, media), do: Meta.fetch_media(config, media)

  @impl true
  def working(config, %{from: to}, state), do: Meta.typing(@api, config, to, state)

  @impl true
  def deliver(config, to, text), do: Meta.deliver(@api, config, to, text)
end
