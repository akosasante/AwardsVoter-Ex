defmodule AwardsVoter.Web.AdminUploadTest do
  use AwardsVoter.Web.ConnCase, async: false

  alias AwardsVoter.Context.Tables.ShowTable

  test "imports nested JSON without creating atoms or using the client filename" do
    unknown_key = "untrusted_key_#{System.unique_integer([:positive])}"
    assert_raise ArgumentError, fn -> String.to_existing_atom(unknown_key) end

    json =
      Jason.encode!(%{
        "name" => "Uploaded show",
        unknown_key => "ignored",
        "categories" => [
          %{"name" => "Category", "contestants" => [%{"name" => "Contestant"}]}
        ]
      })

    conn = upload_json(json, "../../untrusted.json")
    upload = conn.body_params["show_json"]
    assert %Plug.Upload{} = upload
    assert upload.filename == "../../untrusted.json"
    refute upload.path == upload.filename
    assert File.read!(upload.path) == json

    assert "/admin/shows/" <> id = redirected_to(conn)
    show = ShowTable.get(id)
    assert show.name == "Uploaded show"
    assert [%{name: "Category", contestants: [%{name: "Contestant"}]}] = show.categories
    assert_raise ArgumentError, fn -> String.to_existing_atom(unknown_key) end
  end

  test "rejects malformed, non-object, and invalid show JSON" do
    for json <- ["{", "[]", ~s({"categories":[]})] do
      conn = upload_json(json, "show.json")
      assert redirected_to(conn) == "/admin/shows"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Couldn't create show from uploaded JSON"
    end
  end

  defp upload_json(json, filename) do
    boundary = "awards-voter-test-boundary"

    body = [
      "--#{boundary}\r\n",
      ~s(Content-Disposition: form-data; name="show_json"; filename="#{filename}"\r\n),
      "Content-Type: application/json\r\n\r\n",
      json,
      "\r\n--#{boundary}--\r\n"
    ]

    :post
    |> Plug.Test.conn("/admin/shows/json", IO.iodata_to_binary(body))
    |> put_req_header("authorization", "Basic " <> Base.encode64("test-admin:test-password"))
    |> put_req_header("content-type", "multipart/form-data; boundary=#{boundary}")
    |> put_private(:plug_skip_csrf_protection, true)
    |> @endpoint.call(@endpoint.init([]))
  end
end
