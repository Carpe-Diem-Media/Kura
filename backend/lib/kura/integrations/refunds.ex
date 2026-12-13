defmodule Kura.Integrations.Refunds do
  @moduledoc false

  # Financial values cross the boundary as decimal strings. Never round a partial
  # reversal up to the order total or infer a line from its price.
  def classify(
        %{
          "refunds" => %{
            "complete" => true,
            "currency" => currency,
            "order_total" => total,
            "count" => count,
            "items" => items
          },
          "wp_order_id" => order,
          "refunded" => refunded,
          "status" => status
        },
        lines
      )
      when is_list(items) and count === length(items) do
    quantities = Map.new(lines, &{&1["id"], &1["quantity"]})

    with true <- refunded === (items != []),
         true <- is_binary(currency) and Regex.match?(~r/\A[A-Z]{3}\z/, currency),
         {:ok, total} <- money(total),
         true <- Decimal.gt?(total, 0),
         true <- unique_ids?(items),
         true <- Enum.all?(items, &valid_refund?(&1, order, currency)),
         entries = Enum.flat_map(items, & &1["lines"]),
         true <- unique_ids?(entries),
         true <- Enum.all?(entries, &valid_entry?(&1, quantities)),
         true <- Enum.all?(items, &balanced?/1),
         sum = Enum.reduce(items, Decimal.new(0), &Decimal.add(&2, &1["amount"])),
         true <- Decimal.lte?(sum, total) do
      products = Enum.filter(entries, &(&1["type"] == "line_item"))

      returned =
        Enum.reduce(products, %{}, fn entry, acc ->
          qty = -entry["quantity"]
          Map.update(acc, entry["order_item_id"], qty, &(&1 + qty))
        end)

      full = for {id, qty} <- returned, qty == quantities[id], do: id

      cond do
        Enum.any?(returned, fn {id, qty} -> qty > quantities[id] end) ->
          {:error, :refund_review}

        count == 0 and status == "refunded" ->
          {:error, :refund_review}

        count == 0 ->
          {:ok, [], false}

        status == "refunded" and Decimal.equal?(sum, total) ->
          {:ok, Map.keys(quantities), false}

        true ->
          review =
            length(full) != map_size(returned) or length(products) != length(entries) or
              Enum.any?(items, &(&1["lines"] == [])) or status == "refunded" or
              (Decimal.equal?(sum, total) and length(full) != length(lines))

          {:ok, full, review}
      end
    else
      _ -> {:error, :refund_review}
    end
  end

  def classify(_, _), do: {:error, :refund_review}

  defp unique_ids?(items) do
    Enum.all?(items, &(is_map(&1) and is_integer(&1["id"]) and &1["id"] > 0)) and
      length(Enum.uniq_by(items, & &1["id"])) == length(items)
  end

  defp valid_refund?(
         %{
           "parent_id" => order,
           "currency" => currency,
           "amount" => amount,
           "refunded_payment" => true,
           "lines" => lines,
           "line_count" => count
         },
         order,
         currency
       )
       when is_list(lines) and count === length(lines) do
    case money(amount) do
      {:ok, value} -> Decimal.gt?(value, 0)
      _ -> false
    end
  end

  defp valid_refund?(_, _, _), do: false

  defp balanced?(%{"lines" => []}), do: true

  defp balanced?(refund) do
    balance =
      Enum.reduce(refund["lines"], Decimal.new(refund["amount"]), fn line, sum ->
        sum |> Decimal.add(line["total"]) |> Decimal.add(line["tax"])
      end)

    Decimal.equal?(balance, 0)
  end

  defp valid_entry?(
         %{
           "type" => type,
           "order_item_id" => id,
           "quantity" => qty,
           "total" => total,
           "tax" => tax
         },
         quantities
       ) do
    with {:ok, amount} <- money(total), {:ok, tax} <- money(tax) do
      Decimal.lte?(amount, 0) and Decimal.lte?(tax, 0) and
        ((type == "line_item" and Map.has_key?(quantities, id) and is_integer(qty) and
            (qty < 0 or (qty == 0 and (Decimal.lt?(amount, 0) or Decimal.lt?(tax, 0))))) or
           (type in ["fee", "shipping"] and is_integer(id) and id > 0))
    else
      _ -> false
    end
  end

  defp valid_entry?(_, _), do: false

  defp money(value) when is_binary(value) do
    if Regex.match?(~r/\A-?\d{1,18}(?:\.\d{1,8})?\z/, value),
      do: {:ok, Decimal.new(value)},
      else: :invalid
  end

  defp money(_), do: :invalid
end
