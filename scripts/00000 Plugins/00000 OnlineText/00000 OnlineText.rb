# frozen_string_literal: true

module DungeonCritters
  module Online
    module Text
      FILE_ID = 190_000
      KEYS = %i[
        menu_quests menu_crafting menu_ranking menu_cloud menu_profile
        rank_loading rank_error rank_empty rank_title rank_details rank_pages rank_rows rank_retry back
        session_restored email_field password_field register_mode login_mode cloud_retry cloud_status
        input_controls password_requirement enter_credentials invalid_registration creating_account
        registration_verify registration_cancelled registration_conflict registration_unknown
        logging_in logged_in operation_cancelled login_failed logging_out logged_out logout_failed
        profile_loading profile_choose profile_updated profile_failure alias_field profile_controls
        profile_saving alias_taken alias_limited email_unverified profile_http_code profile_http
        restore_cancelled restore_warning slot_label history_error history_loading history_empty history_title
        slot_local slot_pending slot_synced slot_conflict slot_error version_details
        restore_confirm cancel select_rows page_navigation restore_action restore_disabled_action local_branch
        restore_gate restore_no_slot restore_success restore_failure hub_title hub_controls hub_account
        hub_history hub_profile hub_ranking hub_login_required hub_public
        auth_restore_failed auth_invalid auth_retrying auth_retry_stopped auth_unconfigured auth_no_persistence
        cloud_need_compat cloud_ready cloud_queued cloud_queue_error cloud_rebasing cloud_rebase_error
        cloud_pending cloud_conflict cloud_errors cloud_synced cloud_pending_error cloud_conflict_history
        cloud_http_error retry_manual retry_automatic cloud_sync_error cloud_unconfigured rank_query_error
        history_accepted history_conflict history_root menu_active_quest summary_abilities
        compare_title compare_local compare_remote compare_unknown compare_empty compare_use_local
        compare_retry compare_open compare_loading compare_failed compare_build
        resend_mode resend_prompt resend_sending resend_sent resend_limited resend_credentials resend_failed
        cloud_incompatible_build cloud_server_build_missing auth_attempt_limited auth_service_unavailable
        recovery_email_mode recovery_token_mode recovery_email_prompt recovery_token_prompt recovery_code_field
        recovery_clipboard_empty recovery_sending recovery_request_accepted recovery_request_failed
        recovery_checking recovery_invalid recovery_uncertain
        summary_ribbons summary_no_ribbons summary_ribbon_title summary_no_title
        unverified_session_notice unverified_logout_notice hub_verify_required
        restore_replace_warning restore_slot_controls restore_checking restore_replace_slot
        restore_backup_notice restore_marshal_notice restore_code_notice restore_trusted_notice
      ].freeze
      IDS = KEYS.each_with_index.to_h.freeze

      def self.get(key, **values)
        text = ext_text(FILE_ID, IDS.fetch(key))
        values.empty? ? text : format(text, values)
      end
    end
  end
end
