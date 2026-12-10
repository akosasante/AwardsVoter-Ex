defmodule AwardsVoter.Context.ProviderRetry do
  @moduledoc false

  def error(message, headers) do
    case retry_after(headers) do
      nil -> {:error, message}
      seconds -> {:error, %{message: message, retry_after: seconds}}
    end
  end

  def retry_after(headers) do
    value =
      Enum.find_value(headers, fn {name, value} ->
        if String.downcase(to_string(name)) == "retry-after", do: value
      end)

    if is_binary(value) do
      case Integer.parse(String.trim(value)) do
        {seconds, ""} when seconds >= 0 -> seconds
        _ -> retry_after_date(String.trim(value))
      end
    end
  end

  defp retry_after_date(value) do
    with {{_, _, _}, {_, _, _}} = date <- :hackney_date.parse_http_date(value),
         {:ok, naive} <- NaiveDateTime.from_erl(date),
         {:ok, datetime} <- DateTime.from_naive(naive, "Etc/UTC") do
      max(DateTime.diff(datetime, DateTime.utc_now(), :second), 0)
    else
      _ -> nil
    end
  end
end
