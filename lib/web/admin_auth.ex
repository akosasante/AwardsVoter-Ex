defmodule AwardsVoter.Web.AdminAuth do
  @moduledoc false

  import Plug.Conn
  import Phoenix.LiveView

  def init(opts), do: opts

  def call(conn, _opts) do
    with {username, password} <- credentials(),
         {provided_username, provided_password} <- Plug.BasicAuth.parse_basic_auth(conn),
         true <- equal?(username, provided_username) and equal?(password, provided_password) do
      put_session(conn, :admin_auth, fingerprint(username, password))
    else
      _ ->
        conn
        |> delete_session(:admin_auth)
        |> put_resp_header(
          "www-authenticate",
          ~s(Basic realm="AwardsVoter admin", charset="UTF-8")
        )
        |> send_resp(:unauthorized, "Admin authentication required")
        |> halt()
    end
  end

  def on_mount(:default, _params, session, socket) do
    token = session["admin_auth"]

    if authorized?(token) do
      socket =
        attach_hook(socket, :admin_authorization, :handle_event, fn _, _, socket ->
          authorize_event(token, socket)
        end)

      {:cont, socket}
    else
      {:halt, redirect(socket, to: "/admin")}
    end
  end

  defp authorize_event(token, socket) do
    if authorized?(token), do: {:cont, socket}, else: {:halt, redirect(socket, to: "/admin")}
  end

  defp credentials do
    case Application.get_env(:awards_voter, :admin_credentials) do
      {username, password}
      when is_binary(username) and byte_size(username) > 0 and is_binary(password) and
             byte_size(password) > 0 ->
        {username, password}

      _ ->
        nil
    end
  end

  defp authorized?(token) when is_binary(token) do
    case credentials() do
      {username, password} -> equal?(token, fingerprint(username, password))
      nil -> false
    end
  end

  defp authorized?(_), do: false

  defp fingerprint(username, password) do
    secret = AwardsVoter.Web.Endpoint.config(:secret_key_base)

    :crypto.mac(:hmac, :sha256, secret, :erlang.term_to_binary({username, password}))
    |> Base.url_encode64(padding: false)
  end

  defp equal?(left, right) when is_binary(left) and is_binary(right) do
    Plug.Crypto.secure_compare(:crypto.hash(:sha256, left), :crypto.hash(:sha256, right))
  end
end
