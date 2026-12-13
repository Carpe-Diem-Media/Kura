defmodule Kura.Library.PublicationFile do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Library,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  alias Kura.Library.{Actor, PublicationScope}
  require Ash.Query

  postgres do
    table "publication_files"
    repo Kura.Repo
    migration_types version: :integer, size_bytes: :bigint

    custom_indexes do
      index [:scope_id], unique: true, where: "status = 'available'", name: "one_available_file"
    end

    check_constraints do
      check_constraint :version, "positive_file_version", check: "version > 0"
      check_constraint :size_bytes, "positive_size", check: "size_bytes > 0"

      check_constraint :status, "file_verification",
        check: """
        (status IN ('pending','rejected') AND verified_at IS NULL AND sha256 IS NULL) OR
        (status IN ('verified','available','retired') AND verified_at IS NOT NULL AND
         sha256 IS NOT NULL AND sha256 ~ '^[0-9a-f]{64}$')
        """

      check_constraint :status, "file_availability",
        check: """
        (available_at IS NOT NULL) = (status IN ('available','retired')) AND
        (retired_at IS NOT NULL) = (status = 'retired') AND
        (retirement_reason IS NOT NULL) = (status = 'retired')
        """
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:pending]
    default_initial_state :pending

    transitions do
      transition :verify, from: :pending, to: :verified
      transition :reject, from: :pending, to: :rejected
      transition :release, from: :verified, to: :available
      transition :retire, from: :available, to: :retired
    end
  end

  actions do
    defaults [:read]

    read :authorize_download do
      get? true
      argument :file_id, :uuid, allow_nil?: false

      filter expr(
               id == ^arg(:file_id) and status == :available and not is_nil(verified_at) and
                 not is_nil(sha256) and
                 exists(
                   scope.entitlements,
                   user_id == ^actor(:id) and user.status == :active and status == :active
                 )
             )
    end

    action :verify_object, :struct do
      transaction? false
      constraints instance_of: __MODULE__
      argument :file_id, :uuid, allow_nil?: false
      run fn input, _ -> verify_object(input.arguments.file_id) end
    end

    create :create_upload do
      accept [:scope_id, :version, :object_key, :mime_type, :size_bytes]
    end

    update :verify do
      description "Record the digest only after trusted verification of the exact object, format and size."
      accept [:sha256]
      require_attributes [:sha256]
      change transition_state(:verified)
      change set_attribute(:verified_at, &DateTime.utc_now/0)
    end

    update :reject do
      accept []
      change transition_state(:rejected)
    end

    update :release do
      accept []
      change transition_state(:available)
      change set_attribute(:available_at, &DateTime.utc_now/0)
    end

    update :retire do
      description "Withdraw a file with explicit operator approval or during replacement."
      accept [:retirement_reason]
      require_attributes [:retirement_reason]
      change transition_state(:retired)
      change set_attribute(:retired_at, &DateTime.utc_now/0)
    end

    action :replace_file, :struct do
      constraints instance_of: __MODULE__
      transaction? true
      argument :scope_id, :uuid, allow_nil?: false
      argument :replacement_id, :uuid, allow_nil?: false
      argument :reason, :string, allow_nil?: false
      run fn input, _ -> replace(input.arguments) end
    end
  end

  policies do
    policy action(:authorize_download) do
      authorize_if actor_attribute_equals(:__struct__, Kura.Accounts.User)
    end

    policy action(:verify) do
      forbid_if always()
    end

    policy action([:verify_object, :reject]) do
      authorize_if {Actor, kinds: [:system]}
    end

    policy action([:read, :create_upload, :release, :retire, :replace_file]) do
      authorize_if {Actor, kinds: [:operator]}
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :version, :integer, allow_nil?: false, constraints: [min: 1, max: 2_147_483_647]
    attribute :object_key, :string, allow_nil?: false, sensitive?: true
    attribute :mime_type, :string, allow_nil?: false

    attribute :size_bytes, :integer,
      allow_nil?: false,
      constraints: [min: 1, max: 9_223_372_036_854_775_807]

    attribute :sha256, :string, constraints: [match: ~r/\A[0-9a-f]{64}\z/]
    attribute :verified_at, :utc_datetime_usec
    attribute :available_at, :utc_datetime_usec
    attribute :retired_at, :utc_datetime_usec
    attribute :retirement_reason, :string
    timestamps()
  end

  relationships do
    belongs_to :scope, PublicationScope, allow_nil?: false
  end

  identities do
    identity :object_key, [:object_key]
    identity :scope_version, [:scope_id, :version]
  end

  # Only the authorized verify_object action enters here. Fetch persisted
  # identity before I/O and let the state machine guard the final write.
  defp verify_object(id) do
    query = Ash.Query.filter(__MODULE__, id == ^id and status == :pending)

    with {:ok, file} <-
           Ash.read_one(query, load: [:scope], authorize?: false, not_found_error?: true) do
      case Kura.Library.Verification.inspect_object(file) do
        {:ok, digest} -> Ash.update(file, %{sha256: digest}, action: :verify, authorize?: false)
        {:error, :invalid} -> Ash.update(file, %{}, action: :reject, authorize?: false)
        {:error, :unavailable} -> {:error, "Storage verification unavailable"}
      end
    end
  end

  # The authorized command owns both writes. A failed release rolls retirement back.
  defp replace(%{scope_id: scope, replacement_id: id, reason: reason}) do
    files = Ash.Query.filter(__MODULE__, scope_id == ^scope)

    with {:ok, _} <- Ash.get(PublicationScope, scope, lock: :for_update, authorize?: false),
         {:ok, current} <-
           Ash.read_one(Ash.Query.filter(files, status == :available),
             not_found_error?: true,
             authorize?: false
           ),
         {:ok, replacement} <-
           Ash.read_one(Ash.Query.filter(files, id == ^id),
             not_found_error?: true,
             authorize?: false
           ),
         {:ok, _} <-
           Ash.update(current, %{retirement_reason: reason}, action: :retire, authorize?: false) do
      Ash.update(replacement, %{}, action: :release, authorize?: false)
    end
  end
end
