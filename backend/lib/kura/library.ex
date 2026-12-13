defmodule Kura.Library do
  use Ash.Domain,
    otp_app: :kura

  resources do
    resource Kura.Library.Publication

    resource Kura.Library.PublicationScope do
      define :owned_scopes, action: :owned
    end

    resource Kura.Library.PublicationFile do
      define :verify_object, args: [:file_id]
      define :authorize_download, args: [:file_id]
      define :replace_file, args: [:scope_id, :replacement_id, :reason]
    end

    resource Kura.Library.Entitlement do
      define :correct_owner, args: [:new_user_id, :reason, :correlation_ref]
    end

    resource Kura.Library.EntitlementChange
  end
end
