defmodule Pepe.LLM.TrustedRouterTest do
  use ExUnit.Case, async: true

  alias Pepe.Config.Model
  alias Pepe.LLM
  alias Pepe.Providers

  @base "https://api.trustedrouter.com/v1"

  test "the catalog has a TrustedRouter entry with its own address and key" do
    provider = Providers.get("trustedrouter")

    assert provider.base_url == @base
    assert provider.env == "TRUSTEDROUTER_API_KEY"
    assert [%{type: :api_key}] = Providers.auth_methods(provider)
  end

  test "its model list is asked for text models, without the key" do
    {url, headers} = LLM.models_request(%Model{base_url: @base <> "/", api_key: "sk-tr-x"})

    assert url == @base <> "/models?output_modalities=text&view=compact"
    refute Map.has_key?(headers, "authorization")
  end

  test "a key set as a custom header stays out of the model list request too" do
    model = %Model{base_url: @base, headers: %{"Authorization" => "Bearer sk-tr-x", "X-Team" => "a"}}
    {_url, headers} = LLM.models_request(model)

    refute Enum.any?(Map.keys(headers), &(String.downcase(&1) == "authorization"))
    assert headers["X-Team"] == "a"
  end

  test "the host is recognized in any letter case" do
    model = %Model{base_url: "https://API.TrustedRouter.com/v1", api_key: "sk-tr-x"}
    {url, headers} = LLM.models_request(model)

    assert url =~ "output_modalities=text"
    refute Map.has_key?(headers, "authorization")
    assert LLM.headers(model)["x-title"] == "Pepe"
  end

  test "other providers are still asked for their models with the key" do
    {url, headers} = LLM.models_request(%Model{base_url: "https://openrouter.ai/api/v1", api_key: "sk-or-x"})

    assert url == "https://openrouter.ai/api/v1/models"
    assert headers["authorization"] == "Bearer sk-or-x"
  end

  test "chat requests carry the key and the app name, and the name goes nowhere else" do
    headers = LLM.headers(%Model{base_url: @base, api_key: "sk-tr-x"})
    assert headers["authorization"] == "Bearer sk-tr-x"
    assert headers["x-title"] == "Pepe"

    for url <- ["https://openrouter.ai/api/v1", "https://api.trustedrouter.com.example/v1", "http://localhost:11434/v1"] do
      refute Map.has_key?(LLM.headers(%Model{base_url: url, api_key: "k"}), "x-title")
    end
  end
end
