defmodule Pepe.MetaPluginTest do
  use ExUnit.Case, async: false
  use Mimic

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_meta_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    {:ok, "meta", _} = Pepe.Plugins.install("examples/plugins/meta")

    parent = self()

    Mimic.stub(Req, :post, fn url, opts ->
      send(parent, {:posted, url, opts[:json], opts[:auth]})
      {:ok, %{status: 200}}
    end)

    # Ids of their own, so what one test leaves in the store is not read by another.
    n = System.unique_integer([:positive])

    %{ig: Pepe.Webhooks.provider("instagram"), fb: Pepe.Webhooks.provider("messenger"), account: "acc#{n}", user: "user#{n}"}
  end

  defp config(extra \\ %{}), do: %{"config" => Map.merge(%{"access_token" => "tok", "page_access_token" => "page"}, extra)}

  defp dm(account, user, message),
    do: %{
      "entry" => [
        %{"id" => account, "messaging" => [%{"sender" => %{"id" => user}, "recipient" => %{"id" => account}, "message" => message}]}
      ]
    }

  defp echo(account, user, text) do
    %{
      "entry" => [
        %{
          "id" => account,
          "messaging" => [
            %{"sender" => %{"id" => account}, "recipient" => %{"id" => user}, "message" => %{"is_echo" => true, "text" => text}}
          ]
        }
      ]
    }
  end

  defp ig_comment(account, user, extra \\ %{}) do
    value = Map.merge(%{"id" => "c_#{user}", "from" => %{"id" => user, "username" => "ana"}, "text" => "Quanto custa?"}, extra)
    %{"entry" => [%{"id" => account, "changes" => [%{"field" => "comments", "value" => value}]}]}
  end

  defp sent do
    receive do
      {:posted, url, body, _auth} -> [{url, body} | sent()]
    after
      0 -> []
    end
  end

  test "both channels are offered by one package", %{ig: ig, fb: fb} do
    assert ig.name() == "instagram"
    assert fb.name() == "messenger"
  end

  describe "webhook" do
    test "answers Meta's verification only with the chosen word", %{ig: ig} do
      config = config(%{"verify_token" => "abc"})

      assert {:ok, "123"} = ig.verify(config, %{"hub.verify_token" => "abc", "hub.challenge" => "123"})
      assert :error = ig.verify(config, %{"hub.verify_token" => "no", "hub.challenge" => "123"})
      assert :error = ig.verify(config(), %{"hub.challenge" => "123"})
    end

    test "accepts only deliveries signed with the app secret", %{fb: fb} do
      config = config(%{"app_secret" => "s3cret"})
      signature = "sha256=" <> Base.encode16(:crypto.mac(:hmac, :sha256, "s3cret", "{}"), case: :lower)

      assert :ok = fb.authenticate(config, "{}", %{"x-hub-signature-256" => signature})
      assert :error = fb.authenticate(config, "{ }", %{"x-hub-signature-256" => signature})
      assert :error = fb.authenticate(config(), "{}", %{})
    end
  end

  describe "direct messages" do
    test "a message becomes a conversation with its sender", %{ig: ig, account: account, user: user} do
      assert {:ok, [message]} = ig.parse(dm(account, user, %{"mid" => "m1", "text" => "oi"}))
      assert message == %{from: "dm:#{account}:#{user}", sender_id: user, text: "oi", id: "m1"}
    end

    test "echoes, deletions and our own account are ignored", %{ig: ig, account: account, user: user} do
      assert :ignore = ig.parse(echo(account, user, "oi"))
      assert :ignore = ig.parse(dm(account, user, %{"is_deleted" => true, "mid" => "m"}))
      assert :ignore = ig.parse(dm(account, account, %{"text" => "oi"}))
    end

    test "attachments are handed over and shares are named", %{ig: ig, account: account, user: user} do
      attachments = [
        %{"type" => "image", "payload" => %{"url" => "https://lookaside.fbsbx.com/a.jpg"}},
        %{"type" => "ig_reel", "payload" => %{"url" => "https://instagram.com/reel/x"}}
      ]

      assert {:ok, [%{media: [%{kind: "image", filename: "a.jpg"}], text: text}]} =
               ig.parse(dm(account, user, %{"attachments" => attachments}))

      assert text == "(shared a reel: https://instagram.com/reel/x)"
    end

    test "an attachment is only fetched from Meta", %{ig: ig} do
      assert {:error, _} = ig.fetch_media(config(), %{ref: "https://evil.example/x.jpg"})
    end

    test "a reply goes out through each platform's own endpoint", %{ig: ig, fb: fb, account: account, user: user} do
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "Olá")
      assert_received {:posted, "https://graph.instagram.com/v27.0/me/messages", body, {:bearer, "tok"}}
      assert body == %{"recipient" => %{"id" => user}, "message" => %{"text" => "Olá"}}

      assert :ok = fb.deliver(config(), "dm:#{account}:#{user}", "Olá")
      assert_received {:posted, "https://graph.facebook.com/v27.0/me/messages", %{"messaging_type" => "RESPONSE"}, {:bearer, "page"}}
    end

    test "a long reply is cut by bytes, between words", %{ig: ig, account: account, user: user} do
      text = String.duplicate("ação ", 500)
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", text)

      parts = for {_, %{"message" => %{"text" => part}}} <- sent(), do: part
      assert Enum.all?(parts, &(byte_size(&1) <= 1000 and String.valid?(&1)))
      assert Enum.join(parts, " ") == String.trim(text)
    end

    test "says when it has no token", %{ig: ig} do
      assert {:error, :no_access_token} = ig.deliver(%{"config" => %{}}, "dm:a:b", "x")
    end

    test "Messenger shows typing", %{fb: fb, account: account, user: user} do
      assert :ok = fb.working(config(), %{from: "dm:#{account}:#{user}"}, :start)
      assert_received {:posted, _, %{"sender_action" => "typing_on"}, _}
    end
  end

  describe "a person takes over" do
    test "an answer typed in the inbox quiets the agent for that customer", %{ig: ig, account: account, user: user} do
      assert :cont = ig.respond(config(), echo(account, user, "Oi, aqui é a Maria"), %{})

      assert :ignore = ig.parse(dm(account, user, %{"text" => "obrigado"}))
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "resposta atrasada")
      assert sent() == []

      assert {:ok, _} = ig.parse(dm(account, "other#{user}", %{"text" => "oi"}))
    end

    test "the echo of the agent's own message does not", %{ig: ig, account: account, user: user} do
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "Posso ajudar?")
      ig.respond(config(), echo(account, user, "Posso ajudar?"), %{})

      assert {:ok, _} = ig.parse(dm(account, user, %{"text" => "sim"}))
    end

    test "a handoff tells the customer, then stays quiet", %{ig: ig, account: account, user: user} do
      reply = "[[META_HANDOFF]]\nmessage: Vou chamar alguém da equipe.\nreason: Reembolso"
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", reply)

      assert [{_, %{"message" => %{"text" => "Vou chamar alguém da equipe."}}}] = sent()
      assert :ignore = ig.parse(dm(account, user, %{"text" => "ok"}))
    end

    test "skip and unknown directives show the customer nothing extra", %{ig: ig, account: account, user: user} do
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "[[META_SKIP]]")
      assert sent() == []

      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "Oi.\n[[META_DELETE]]\ntudo")
      assert [{_, %{"message" => %{"text" => "Oi."}}}] = sent()
    end
  end

  describe "when something goes wrong" do
    test "a handoff whose notice fails leaves the agent answering", %{ig: ig, account: account, user: user} do
      Mimic.stub(Req, :post, fn _url, _opts -> {:ok, %{status: 500, body: %{}}} end)

      assert {:error, _} = ig.deliver(config(), "dm:#{account}:#{user}", "[[META_HANDOFF]]\nmessage: Um momento.")
      assert {:ok, _} = ig.parse(dm(account, user, %{"text" => "oi"}))
    end

    test "the rest of a long reply is held once a person answers", %{ig: ig, account: account, user: user} do
      parent = self()

      Mimic.stub(Req, :post, fn _url, opts ->
        send(parent, {:part, opts[:json]})
        ig.respond(config(), echo(account, user, "Deixa comigo"), %{})
        {:ok, %{status: 200}}
      end)

      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", String.duplicate("palavra ", 400))
      assert_received {:part, _}
      refute_received {:part, _}
    end

    test "the same words typed by a person to another customer still count", %{ig: ig, account: account, user: user} do
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "Olá")
      ig.respond(config(), echo(account, "other#{user}", "Olá"), %{})

      assert :ignore = ig.parse(dm(account, "other#{user}", %{"text" => "oi"}))
    end

    test "an oversized character does not hang the delivery", %{ig: ig, account: account, user: user} do
      assert :ok = ig.deliver(config(), "dm:#{account}:#{user}", "a" <> String.duplicate("\u0301", 800))
      assert Enum.all?(sent(), fn {_, %{"message" => %{"text" => part}}} -> byte_size(part) <= 1000 end)
    end
  end

  describe "comments" do
    test "are acknowledged without waking the agent unless turned on", %{ig: ig, account: account, user: user} do
      assert {:reply, 200, _, _} = ig.respond(config(), ig_comment(account, user), %{})
      assert :cont = ig.respond(config(%{"comments" => "public"}), ig_comment(account, user), %{})
      assert :cont = ig.respond(config(), dm(account, user, %{"text" => "oi"}), %{})
    end

    test "only new top level comments by others are taken", %{ig: ig, account: account, user: user} do
      assert {:ok, [%{from: from, name: "ana", text: text}]} = ig.parse(ig_comment(account, user))
      assert from == "comment:#{account}:c_#{user}:#{user}"
      assert text == "Public comment by ana on one of our posts: Quanto custa?"

      assert :ignore = ig.parse(ig_comment(account, user, %{"parent_id" => "c0"}))
      assert :ignore = ig.parse(ig_comment(account, account))
    end

    test "a Page comment is read from the feed", %{fb: fb, account: account, user: user} do
      value = %{
        "item" => "comment",
        "verb" => "add",
        "comment_id" => "p_c",
        "post_id" => "p",
        "parent_id" => "p",
        "message" => "Tem estoque?",
        "from" => %{"id" => user, "name" => "Ana"}
      }

      payload = fn value -> %{"entry" => [%{"id" => account, "changes" => [%{"field" => "feed", "value" => value}]}]} end

      assert {:ok, [%{from: "comment:" <> _}]} = fb.parse(payload.(value))
      assert :ignore = fb.parse(payload.(%{value | "verb" => "edited"}))
      assert :ignore = fb.parse(payload.(%{value | "parent_id" => "p_other"}))
    end

    test "public mode answers under the comment, and privately only when asked", %{ig: ig, account: account, user: user} do
      reply = "Te chamei no direct!\n[[META_PRIVATE]]\nmessage: O valor é R$ 10."
      assert :ok = ig.deliver(config(%{"comments" => "public"}), "comment:#{account}:c_#{user}:#{user}", reply)

      assert [{public, %{"message" => "Te chamei no direct!"}}, {private, body}] = sent()
      assert public == "https://graph.instagram.com/v27.0/c_#{user}/replies"
      assert private == "https://graph.instagram.com/v27.0/me/messages"
      assert body == %{"recipient" => %{"comment_id" => "c_#{user}"}, "message" => %{"text" => "O valor é R$ 10."}}
    end

    test "private mode never posts in public, and a comment gets one private reply", %{fb: fb, account: account, user: user} do
      to = "comment:#{account}:c_#{user}:#{user}"

      assert :ok = fb.deliver(config(%{"comments" => "private"}), to, "O valor é R$ 10.")
      assert :ok = fb.deliver(config(%{"comments" => "private"}), to, "De novo")

      assert [{"https://graph.facebook.com/v27.0/me/messages", %{"recipient" => %{"comment_id" => _}}}] = sent()
    end

    test "nothing is posted when comments are off or the agent skips", %{ig: ig, account: account, user: user} do
      to = "comment:#{account}:c_#{user}:#{user}"

      assert :ok = ig.deliver(config(), to, "oi")
      assert :ok = ig.deliver(config(%{"comments" => "public"}), to, "[[META_SKIP]]")
      assert sent() == []
    end
  end
end
