defmodule Cara.HTTPClientStub do
  @moduledoc "Stub for HTTPClient"
  @behaviour Cara.HTTPClientBehaviour

  def get(_url, _opts), do: {:error, :econnrefused}
  def post(_url, _opts), do: {:error, :econnrefused}
end
