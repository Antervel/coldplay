defmodule Cara.Repo.Migrations.AddParentColumnsToAuditMessages do
  use Ecto.Migration

  def change do
    alter table(:audit_messages) do
      add :parent_branch_id, :string
      add :parent_message_id, :string
    end
  end
end
