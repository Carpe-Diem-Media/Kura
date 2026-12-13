defmodule Kura.Integrations do
  use Ash.Domain,
    otp_app: :kura

  resources do
    resource Kura.Integrations.IntegrationEvent
    resource Kura.Integrations.OrderSync
    resource Kura.Integrations.ProductMapping
    resource Kura.Integrations.MappingRevision
  end
end
