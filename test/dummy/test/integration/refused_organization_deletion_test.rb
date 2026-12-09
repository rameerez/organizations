# frozen_string_literal: true

require "test_helper"

# A host app can refuse to delete an organization: a before_destroy that adds
# an error and throws :abort (an active subscription, say), or a
# `dependent: :restrict_with_error` association. The engine's destroy action
# used to call `destroy!` without a rescue, so the owner got a 500 instead of
# the reason. It must answer like a refused form, and nothing may change.
#
# Run: cd test/dummy && bin/rails test test/integration/refused_organization_deletion_test.rb

# The host-style veto of this test, keyed on a metadata flag so it never
# touches another test's organization. Declared after the gem's cascades, so
# the memberships and invitations are already destroyed when it throws: the
# rollback has to bring them back.
Organizations::Organization.before_destroy(if: -> { metadata["refuse_deletion"].present? }) do
  errors.add(:base, "Cancel the subscription in Billing first.") if metadata["refuse_deletion"] == "with_message"
  throw :abort
end

class RefusedOrganizationDeletionTest < ActionDispatch::IntegrationTest
  setup do
    @owner = User.create!(email: "owner-#{SecureRandom.hex(4)}@example.com", name: "Owner")
    @org = Organizations::Organization.create_with_owner!(owner: @owner, name: "Subscribed",
                                                          metadata: { "refuse_deletion" => "with_message" })
    @org.add_member!(User.create!(email: "member-#{SecureRandom.hex(4)}@example.com", name: "Member"))
    @invitation = @org.send_invite_to!("guest-#{SecureRandom.hex(4)}@example.com", invited_by: @owner)

    post switch_user_path, params: { email: @owner.email }
    post "/organizations/switch/#{@org.id}"
  end

  test "HTML: a refused deletion goes back with the host's reason, and nothing changes" do
    delete "/organizations/#{@org.id}", headers: { "HTTP_REFERER" => "http://www.example.com/organizations/#{@org.id}/edit" }

    assert_redirected_to "http://www.example.com/organizations/#{@org.id}/edit"
    assert_equal "Cancel the subscription in Billing first.", flash[:alert]
    assert_everything_kept
  end

  test "JSON: a refused deletion answers 422 with the host's reason, and nothing changes" do
    delete "/organizations/#{@org.id}", as: :json

    assert_response 422
    assert_equal({ "error" => "Cancel the subscription in Billing first." }, response.parsed_body)
    assert_everything_kept
  end

  test "a refusal without a message gets the gem's generic one" do
    @org.update_columns(metadata: { "refuse_deletion" => "silently" })

    delete "/organizations/#{@org.id}", as: :json

    assert_response 422
    assert_equal({ "error" => Organizations.t(:"errors.organization_not_destroyed", organization: @org) },
                 response.parsed_body)
    assert_everything_kept
  end

  test "an organization nothing refuses is still deleted" do
    @org.update_columns(metadata: {})

    delete "/organizations/#{@org.id}", as: :json

    assert_response :no_content
    assert_not Organizations::Organization.exists?(@org.id)
  end

  private

  def assert_everything_kept
    assert Organizations::Organization.exists?(@org.id)
    assert_equal 2, @org.memberships.count
    assert_equal @owner, @org.reload.owner
    assert Organizations::Invitation.exists?(@invitation.id)
    assert_equal @org.id, session[:current_organization_id]
  end
end
