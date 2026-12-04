defmodule Pepe.ChatwootPluginTest do
  use ExUnit.Case, async: false
  use Mimic

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_chatwoot_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    {:ok, "chatwoot", _} = Pepe.Plugins.install("examples/plugins/chatwoot")

    {:ok, server} = Agent.start_link(fn -> %{status: "pending", labels: ["vip"], posts: [], fail: []} end)
    fake_chatwoot(server)

    # A conversation of its own, so what one test leaves in the store is not read by another.
    %{mod: Pepe.Webhooks.provider("chatwoot"), server: server, id: Integer.to_string(System.unique_integer([:positive]))}
  end

  test "the channel's form follows Pepe's language, with every field translated", %{mod: mod} do
    previous = Pepe.Config.locale()
    on_exit(fn -> Pepe.Config.set_locale(previous) end)

    Pepe.Config.set_locale("en")
    english = mod.config_schema()
    assert %{"label" => "Chatwoot URL"} = hd(english)

    for {locale, label} <- [{"pt_BR", "URL do Chatwoot"}, {"pt_PT", "URL do Chatwoot"}, {"es", "URL de Chatwoot"}] do
      Pepe.Config.set_locale(locale)
      fields = mod.config_schema()
      assert %{"key" => "base_url", "label" => ^label} = hd(fields)
      assert Enum.map(fields, & &1["key"]) == Enum.map(english, & &1["key"])

      for {field, original} <- Enum.zip(fields, english) do
        assert field["hint"] != original["hint"], "#{locale} #{field["key"]}"
      end
    end
  end

  defp config(extra \\ %{}) do
    %{"config" => Map.merge(%{"base_url" => "https://cw.example", "account_id" => "1", "api_token" => "tok"}, extra)}
  end

  # Answers the handful of endpoints the plugin calls, and remembers every write.
  defp fake_chatwoot(server) do
    Mimic.stub(Req, :get, fn url, _opts -> read(Agent.get(server, & &1), String.ends_with?(url, "/labels")) end)

    Mimic.stub(Req, :post, fn url, opts ->
      path = url |> String.split("/conversations/") |> List.last() |> String.split("/", parts: 2) |> Enum.at(1)
      body = opts[:json] || Map.new(opts[:form_multipart])

      Agent.get_and_update(server, &write(%{&1 | posts: &1.posts ++ [{path, body}]}, path, body))
    end)
  end

  defp read(state, true), do: {:ok, %{status: 200, body: %{"payload" => state.labels}}}

  defp read(state, false) do
    if "show" in state.fail,
      do: {:ok, %{status: 401, body: %{}}},
      else: {:ok, %{status: 200, body: %{"status" => state.status}}}
  end

  defp write(state, path, body) do
    cond do
      path in state.fail ->
        {{:ok, %{status: 422, body: %{"error" => "no"}}}, state}

      path == "toggle_status" ->
        {{:ok, %{status: 200, body: %{"payload" => %{"current_status" => body["status"]}}}}, %{state | status: body["status"]}}

      true ->
        {{:ok, %{status: 200, body: %{}}}, state}
    end
  end

  defp posts(server), do: Agent.get(server, & &1.posts)
  defp status(server), do: Agent.get(server, & &1.status)
  defp set(server, key, value), do: Agent.update(server, &Map.put(&1, key, value))

  defp public(server), do: for({"messages", %{} = body} <- posts(server), !body["private"], do: body["content"])
  defp notes(server), do: for({"messages", %{"private" => true} = body} <- posts(server), do: body["content"])

  @handoff """
  [[CHATWOOT_HANDOFF]]
  message: I'm passing your case to a specialist.
  reason: Asks about commission.
  """

  describe "handoff" do
    test "tells the customer once, leaves a note and opens the conversation", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(), id, @handoff)

      assert public(server) == ["I'm passing your case to a specialist."]
      assert notes(server) == ["Handed off by the assistant. Reason: Asks about commission."]
      assert status(server) == "open"
      refute inspect(posts(server)) =~ "CHATWOOT"
      refute Enum.any?(posts(server), &match?({"assignments", _}, &1))
    end

    test "sends the reply and the directive's message as one message", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(), id, "One moment.\n\n```\n" <> @handoff <> "```")
      assert public(server) == ["One moment.\n\nI'm passing your case to a specialist."]
      assert notes(server) == ["Handed off by the assistant. Reason: Asks about commission."]
    end

    test "falls back to the configured notice and note", %{mod: mod, server: server, id: id} do
      config = config(%{"handoff_message" => "Vou encaminhar.", "handoff_note_prefix" => "Transferido pela Naty. Motivo:"})

      assert :ok = mod.deliver(config, id, "[[CHATWOOT_HANDOFF]]\nreason: Comissão")

      assert public(server) == ["Vou encaminhar."]
      assert notes(server) == ["Transferido pela Naty. Motivo: Comissão"]
    end

    test "the configured notice follows a reply that brought no message of its own", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(%{"handoff_message" => "Vou encaminhar."}), id, "Um momento.\n[[CHATWOOT_HANDOFF]]")
      assert public(server) == ["Um momento.\n\nVou encaminhar."]
    end

    test "not knowing the status, it opens without touching the assignment", %{mod: mod, server: server, id: id} do
      set(server, :fail, ["show"])

      assert :ok = mod.deliver(config(%{"handoff_team_id" => "3"}), id, @handoff)

      assert status(server) == "open"
      refute Enum.any?(posts(server), &match?({"assignments", _}, &1))
    end

    test "assigns the configured team and person", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(%{"handoff_team_id" => "3", "handoff_assignee_id" => 9}), id, @handoff)

      assert for({"assignments", body} <- posts(server), do: body) == [%{"team_id" => "3"}, %{"assignee_id" => "9"}]
    end

    test "repeating it changes nothing once the conversation is open", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(), id, @handoff)
      before = posts(server)

      assert :ok = mod.deliver(config(), id, @handoff)
      assert posts(server) == before
    end

    test "a failed note or assignment still opens the conversation", %{mod: mod, server: server, id: id} do
      set(server, :fail, ["assignments"])
      assert :ok = mod.deliver(config(%{"handoff_team_id" => "3"}), id, @handoff)
      assert status(server) == "open"
    end

    test "when it cannot open, the failure is reported and the customer is not told twice", %{mod: mod, server: server, id: id} do
      set(server, :fail, ["toggle_status"])
      assert {:error, {:http, 422, _}} = mod.deliver(config(), id, @handoff)
      assert status(server) == "pending"

      set(server, :fail, [])
      assert :ok = mod.deliver(config(), id, @handoff)

      assert public(server) == ["I'm passing your case to a specialist."]
      assert [_] = notes(server)
      assert status(server) == "open"
    end

    test "a message arriving after it is left to the team", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(), id, @handoff)

      assert :ignore =
               mod.parse(%{
                 "event" => "message_created",
                 "message_type" => "incoming",
                 "content" => "oi?",
                 "conversation" => %{"id" => id, "status" => status(server)}
               })
    end
  end

  describe "other directives" do
    test "resolve says goodbye, then resolves", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(), id, "Glad to help!\n[[CHATWOOT_RESOLVE]]\nreason: Answered.")

      assert public(server) == ["Glad to help!"]
      assert notes(server) == ["Resolved by the assistant: Answered."]
      assert status(server) == "resolved"
    end

    test "nothing is resolved when the goodbye does not go out", %{mod: mod, server: server, id: id} do
      set(server, :fail, ["messages"])
      assert {:error, {:http, 422, _}} = mod.deliver(config(), id, "Bye!\n[[CHATWOOT_RESOLVE]]")
      assert status(server) == "pending"
    end

    test "a resolve that cannot read the status says so", %{mod: mod, server: server, id: id} do
      set(server, :fail, ["show"])
      assert {:error, {:http, 401, _}} = mod.deliver(config(), id, "Bye!\n[[CHATWOOT_RESOLVE]]")
      assert status(server) == "pending"
    end

    test "resolve leaves a conversation a person took over alone", %{mod: mod, server: server, id: id} do
      set(server, :status, "open")
      assert :ok = mod.deliver(config(), id, "Done.\n[[CHATWOOT_RESOLVE]]")
      assert status(server) == "open"
    end

    test "notes, labels and priority ride along with an ordinary reply", %{mod: mod, server: server, id: id} do
      reply = """
      Here you go.
      [[CHATWOOT_NOTE]]
      text: Prefers email.
      Second line.
      [[CHATWOOT_LABELS]]
      labels: Billing, Refund Request, vip
      this trailing prose is not a label
      [[CHATWOOT_PRIORITY]]
      priority: High
      """

      assert :ok = mod.deliver(config(), id, reply)

      assert public(server) == ["Here you go."]
      assert notes(server) == ["Prefers email.\nSecond line."]
      assert {"labels", %{"labels" => ["vip", "billing", "refund-request"]}} in posts(server)
      assert {"toggle_priority", %{"priority" => "high"}} in posts(server)
      assert status(server) == "pending"
    end

    test "an unknown or broken directive is never shown to the customer", %{mod: mod, server: server, id: id} do
      assert :ok = mod.deliver(config(), id, "Hi.\n[[CHATWOOT_DELETE]]\neverything\n[[CHATWOOT_oops")
      assert public(server) == ["Hi."]
      assert [_] = posts(server)
    end
  end

  describe "incoming messages" do
    defp incoming(extra) do
      Map.merge(
        %{
          "event" => "message_created",
          "message_type" => "incoming",
          "content" => "oi",
          "id" => 7,
          "conversation" => %{"id" => 42, "status" => "pending"}
        },
        extra
      )
    end

    test "resolved conversations are ignored", %{mod: mod} do
      assert :ignore = mod.parse(incoming(%{"conversation" => %{"id" => 42, "status" => "resolved"}}))
    end

    test "an empty email is read by its subject, and ignored only without both", %{mod: mod} do
      email = %{"content" => nil, "content_attributes" => %{"email" => %{"subject" => "Boleto"}}}

      assert {:ok, [%{text: "Subject: Boleto"}]} = mod.parse(incoming(email))
      assert :ignore = mod.parse(incoming(%{"content" => ""}))
    end

    test "automatic email is not answered", %{mod: mod} do
      assert :ignore = mod.parse(incoming(%{"content_attributes" => %{"email" => %{"auto_reply" => true}}}))
      assert :ignore = mod.parse(incoming(%{"sender" => %{"email" => "no-reply@shop.example"}}))
      assert :ignore = mod.parse(incoming(%{"content_attributes" => %{"email" => %{"from" => ["MAILER-DAEMON@mx.example"]}}}))
      assert {:ok, [%{name: "Ana"}]} = mod.parse(incoming(%{"sender" => %{"name" => "Ana", "email" => "ana@shop.example"}}))
    end

    test "attachments are handed over, even without text", %{mod: mod} do
      attachment = %{"data_url" => "https://cw.example/rails/blobs/nota%20fiscal.pdf", "file_type" => "file", "file_size" => 10}

      assert {:ok, [%{text: "", media: [media]}]} = mod.parse(incoming(%{"content" => nil, "attachments" => [attachment]}))
      assert %{kind: "document", filename: "nota fiscal.pdf", size: 10} = media
    end

    test "an attachment is only fetched from the connected Chatwoot", %{mod: mod} do
      assert {:error, :bad_attachment_url} = mod.fetch_media(config(), %{ref: "https://evil.example/x.pdf"})
    end
  end

  test "a file is sent into the conversation", %{mod: mod, server: server, id: id} do
    path = Path.join(System.tmp_dir!(), "report_#{id}.txt")
    File.write!(path, "hello")
    on_exit(fn -> File.rm(path) end)

    assert :ok = mod.deliver_file(config(), id, path, "Here it is")
    assert [{"messages", %{content: "Here it is", message_type: "outgoing"}}] = posts(server)
  end

  test "shows typing while the agent works", %{mod: mod, server: server, id: id} do
    assert :ok = mod.working(config(), %{from: id}, :start)
    assert posts(server) == [{"toggle_typing_status", %{"typing_status" => "on"}}]
  end
end
