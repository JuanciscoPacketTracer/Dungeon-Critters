# frozen_string_literal: true

module DungeonCritters
  module Online
    class CloudSaveMenuEntry
      class << self
        def register_with(menu)
          menu.register_button(:open_cloud_saves) { true }
          menu.prepend(MenuMethods) unless menu.ancestors.include?(MenuMethods)
        end
      end

      module MenuMethods
        def open_cloud_saves
          local_only = !CloudSaveRuntime.configured? || !GameAuthRuntime.configured? ||
                       !GameAuthRuntime.authenticated? || !GameAuthRuntime.email_verified?
          call_scene(
            CloudSaveScene,
            CloudSaveRuntime.client,
            CloudSaveRuntime.local_slot,
            CloudSaveRuntime.compatibility_id,
            false,
            local_only
          )
        end
      end
    end

    CloudSaveMenuEntry.register_with(GamePlay::Menu) if defined?(GamePlay::Menu)

    class PublicProfileMenuEntry
      class << self
        def register_with(menu)
          menu.register_button(:open_public_profile) do
            CloudSaveRuntime.api_available? && GameAuthRuntime.configured? &&
              GameAuthRuntime.authenticated? && GameAuthRuntime.email_verified?
          end
          menu.prepend(MenuMethods) unless menu.ancestors.include?(MenuMethods)
        end
      end

      module MenuMethods
        def open_public_profile
          call_scene(PublicProfileScene, CloudSaveRuntime.client)
        end
      end
    end

    PublicProfileMenuEntry.register_with(GamePlay::Menu) if defined?(GamePlay::Menu)

    if defined?(GamePlay::BaseCleanUpdate)
      class PublicProfileScene < GamePlay::BaseCleanUpdate
        def initialize(client)
          super()
          @client = client
          @operation = @client.request_async(method: :get, path: '/v1/me/profile')
          @alias_name = +''
          @status = Text.get(:profile_loading)
          @running = true
          @saving = false
          @ready = false
          @editing_alias = false
          @operation_kind = :load
        end

        def update_inputs
          if (text = Input.get_text)
            Input.clear
            if text.include?("\e")
              @running = false
              return false
            end
            if @ready && !@operation && !@saving
              submit = false
              text.each_char do |character|
                case character.ord
                when 10, 13
                  submit = true
                when 8, 32..Float::INFINITY
                  @alias_name = +'' unless @editing_alias
                  @editing_alias = true
                  character.ord == 8 ? @alias_name.chop! : @alias_name << character
                end
              end
              return submit_alias if submit
            end
          end
          if Input.trigger?(:B) && !TextInputControls.shift_pressed?
            @running = false
            return false
          end
          submit_alias if Input.trigger?(:A) && !@operation && !@saving

          true
        end

        def update_graphics
          @base_ui&.update_background_animation
          if @operation
            response = @operation.poll
            if response
              @operation = nil
              if !response.status.to_i.between?(200, 299)
                @status = profile_error(response)
                @saving = false
              else
                profile = JSON.parse(response.body.to_s)
                @alias_name = profile.fetch('public_alias').to_s
                @editing_alias = false
                if @operation_kind == :load
                  @ready = true
                  @status = Text.get(:profile_choose)
                else
                  @status = Text.get(:profile_updated)
                  @saving = false
                end
              end
            end
          end
          @alias_text.text = Text.get(:alias_field, alias: @alias_name) if @alias_text
          update_status_text
        rescue StandardError => error
          @operation = nil
          @saving = false
          @status = Text.get(:profile_failure, error: error.message)
          update_status_text
        end

        private

        def create_graphics
          create_viewport if respond_to?(:create_viewport, true)
          @base_ui = UI::GenericBase.new(@viewport, [], UI::GenericBase::DEFAULT_KEYS, hide_background_and_button: true)
          @window = UI::Window.new(@viewport, 16, 48, 288, 144)
          builder = @window.window_builder
          width = @window.width - builder[4] - builder[-2]
          @alias_text = @window.add_text(0, 0, width, 16, '')
          @status_text = @window.add_text(0, 24, width, 16, '')
          @window.add_text(0, 80, width, 16, Text.get(:profile_controls))
        end

        def update_status_text
          return unless @status_text && @displayed_status != @status

          @status_text.multiline_text = @status
          @displayed_status = @status.dup
        end

        def submit_alias
          return unless @ready

          @saving = true
          @status = Text.get(:profile_saving)
          @operation = @client.request_async(
            method: :patch,
            path: '/v1/me/profile',
            body: { 'public_alias' => @alias_name }
          )
          @operation_kind = :update
        end

        def profile_error(response)
          code = JSON.parse(response.body.to_s).fetch('code')
          case code
          when 'alias_unavailable' then Text.get(:alias_taken)
          when 'alias_change_limited' then Text.get(:alias_limited)
          when 'email_unverified' then Text.get(:email_unverified)
          else Text.get(:profile_http_code, status: response.status, code: code)
          end
        rescue JSON::ParserError, KeyError
          Text.get(:profile_http, status: response.status)
        end
      end

      class CloudSaveScene < GamePlay::BaseCleanUpdate
        VISIBLE_ROWS = 4

        def initialize(client, slot, compatibility_id, allow_restore = false, local_only = false)
          super()
          @client = client
          @slot = slot
          @compatibility_id = compatibility_id
          @allow_restore = allow_restore
          @local_only = local_only
          @screen = CloudSaveHistoryScreen.new(client, slot)
          @status = ''
          @confirming_restore = false
          @visible_offset = 0
        end

        def update_inputs
          return true if @restore_operation
          return update_comparison_inputs if @comparison
          return close if Input.trigger?(:B) && !@confirming_restore
          return true if @local_only
          if Input.trigger?(:B) && @confirming_restore
            @screen.discard_download
            @confirming_restore = false
            @status = Text.get(:restore_cancelled)
            return false
          end
          return true if @confirming_restore && !Input.trigger?(:A)
          if !@confirming_restore && Input.trigger?(:X) &&
             CloudSaveRuntime.slot_status(@slot) == :conflict
            return open_comparison
          end
          return navigate_selection(-1) if Input.trigger?(:UP)
          return navigate_selection(1) if Input.trigger?(:DOWN)
          if @allow_restore && !@confirming_restore && TextInputControls.shift_pressed?
            return navigate_slot(-1) if Input.trigger?(:LEFT)
            return navigate_slot(1) if Input.trigger?(:RIGHT)
          end
          return navigate_page(-1) if Input.trigger?(:LEFT) && @screen.has_previous_page?
          return navigate_page(1) if Input.trigger?(:RIGHT) && @screen.has_next_page?
          if Input.trigger?(:A) && @screen.state == :error
            @status = ''
            return @screen.start_load
          end
          activate_selection if Input.trigger?(:A)

          true
        end

        def update_graphics
          @base_ui&.update_background_animation
          if @comparison
            update_comparison_graphics
            return
          end
          @screen.update
          finish_restore if @restore_operation
          if @screen.downloaded_version && !@confirming_restore
            @confirming_restore = true
            @status = Text.get(:restore_replace_warning)
          end
          if @confirming_restore
            render_restore_warning
            return
          end
          if @status_text && @displayed_status != status_text
            @displayed_status = status_text
            @status_text.multiline_text = @displayed_status
          end
          @slot_status_text.text = Text.get(:slot_label, slot: @slot, status: slot_status_label) if @slot_status_text
          @row_texts&.each_with_index do |texts, index|
            version = @screen.versions[@visible_offset + index]
            texts[0].text = version ? version_text(version, @visible_offset + index) : ''
            texts[1].text = version ? version_details(version) : ''
          end
          if @controls_text
            @controls_text[0].text, @controls_text[1].text = controls_text
          end
        end

        private

        def render_restore_warning
          @displayed_status = nil
          @status_text.text = @status if @status_text
          @slot_status_text.text = Text.get(:restore_replace_slot, slot: @slot) if @slot_status_text
          warnings = %i[restore_backup_notice restore_marshal_notice restore_code_notice restore_trusted_notice]
          @row_texts&.each_with_index do |texts, index|
            texts[0].text = Text.get(warnings[index])
            texts[1].text = ''
          end
          if @controls_text
            @controls_text[0].text, @controls_text[1].text =
              @restore_operation ? ['', ''] : [Text.get(:restore_confirm), Text.get(:cancel)]
          end
        end

        def create_graphics
          create_viewport if respond_to?(:create_viewport, true)
          @base_ui = UI::GenericBase.new(@viewport, [], UI::GenericBase::DEFAULT_KEYS, hide_background_and_button: true)
          @window = UI::Window.new(@viewport, 8, 8, 304, 224)
          @status_text = @window.add_text(0, 0, 272, 16, '')
          @slot_status_text = @window.add_text(0, 34, 272, 16, '')
          @row_texts = VISIBLE_ROWS.times.map do |index|
            [
              @window.add_text(0, 52 + (index * 30), 272, 16, ''),
              @window.add_text(12, 66 + (index * 30), 260, 16, '')
            ]
          end
          @controls_text = [
            @window.add_text(0, 174, 272, 16, ''),
            @window.add_text(0, 190, 272, 16, '')
          ]
          @comparison_window = UI::Window.new(@viewport, 8, 8, 304, 224)
          @comparison_window.visible = false
          @comparison_title = @comparison_window.add_text(0, 0, 272, 16, Text.get(:compare_title))
          @comparison_local_label = @comparison_window.add_text(0, 22, 272, 16, Text.get(:compare_local))
          @comparison_local_texts = [38, 54, 70].map { |y| @comparison_window.add_text(0, y, 272, 16, '') }
          @comparison_remote_label = @comparison_window.add_text(0, 94, 272, 16, Text.get(:compare_remote))
          @comparison_remote_texts = [110, 126, 142].map { |y| @comparison_window.add_text(0, y, 272, 16, '') }
          @comparison_status = @comparison_window.add_text(0, 162, 272, 16, '')
          @comparison_controls = @comparison_window.add_text(0, 190, 272, 16, '')
          @screen.start_load unless @local_only
        end

        def status_text
          return local_only_status if @local_only
          return Text.get(:history_error, error: @screen.error) if @screen.state == :error
          return Text.get(:history_loading) if @screen.state == :loading && @status.empty?
          return @status unless @status.empty?
          return Text.get(:history_empty) if @screen.versions.empty?

          Text.get(:history_title, slot: @slot)
        end

        def local_only_status
          return Text.get(:auth_unconfigured) unless GameAuthRuntime.configured?
          return Text.get(:cloud_unconfigured) unless CloudSaveRuntime.configured?
          if GameAuthRuntime.authenticated? && !GameAuthRuntime.email_verified?
            return Text.get(:hub_verify_required)
          end

          message = GameAuthRuntime.status_message
          message.to_s.empty? ? Text.get(:hub_login_required) : message
        end

        def slot_status_label
          {
            local: :slot_local, pending: :slot_pending, synced: :slot_synced,
            conflict: :slot_conflict, error: :slot_error
          }.fetch(scene_slot_status).then { |key| Text.get(key) }
        end

        def scene_slot_status
          CloudSaveRuntime.slot_status(@slot)
        rescue CloudSaveClient::ContractError, IOError, SystemCallError => error
          @status = Text.get(:cloud_pending_error, error: error.message)
          :error
        end

        def version_text(version, index)
          marker = index == @screen.selected_index ? '> ' : '  '
          parent = version['parent_version_id'] ? version['parent_version_id'][0, 8] : Text.get(:history_root)
          accepted_on = version['accepted_at'][0, 10]
          status = { 'accepted' => :history_accepted, 'conflict' => :history_conflict }.fetch(version['status'])
          "#{marker}#{Text.get(status)} #{accepted_on} p#{parent}"
        end

        def version_details(version)
          Text.get(:version_details, medals: version['medals'], species: version['species_caught'],
                   time: format_play_time(version['play_time_seconds']))
        end

        def format_play_time(seconds)
          hours, remainder = seconds.divmod(3_600)
          minutes, seconds = remainder.divmod(60)
          format('%02d:%02d:%02d', hours, minutes, seconds)
        end

        def controls_text
          return ['', Text.get(:back)] if @local_only
          return [Text.get(:restore_confirm), Text.get(:cancel)] if @confirming_restore

          navigation = [Text.get(:select_rows)]
          navigation << Text.get(:restore_slot_controls) if @allow_restore
          actions = if scene_slot_status == :conflict
                      [Text.get(:compare_open)]
                    else
                      [Text.get(@allow_restore && CloudSaveRuntime.remote_restore_enabled? ? :restore_action : :restore_disabled_action)]
                    end
          actions << Text.get(:back)
          actions.unshift(Text.get(:page_navigation)) if @screen.has_previous_page? || @screen.has_next_page?
          [navigation.join(' | '), actions.join(' | ')]
        end

        def activate_selection
          if @confirming_restore
            restore_selected_version
          elsif scene_slot_status == :conflict
            open_comparison
          elsif !@allow_restore || !CloudSaveRuntime.remote_restore_enabled?
            @status = Text.get(:restore_gate)
          elsif @screen.selected_version
            @screen.download_selected
            @status = ''
          end
        end

        def open_comparison
          local = CloudSaveRuntime.conflict_details(@slot)
          unless local
            @status = Text.get(:compare_failed, error: Text.get(:compare_unknown))
            return false
          end

          @comparison_local = local
          upload_id = local.fetch('upload_id')
          raise CloudSaveClient::ContractError, 'invalid local upload id' unless upload_id.is_a?(String) && !upload_id.empty?

          @comparison_fallback = local_comparison_version
          @comparison = CloudSaveConflictComparison.new(
            @client, @slot, local['conflict_version_id'], expected_local: local
          )
          @comparison.start_load
          @window.visible = false if @window
          @comparison_window.visible = true if @comparison_window
          false
        rescue StandardError => error
          @comparison = nil
          @status = Text.get(:compare_failed, error: error.message)
          false
        end

        def update_comparison_inputs
          if Input.trigger?(:B)
            close_comparison
          elsif Input.trigger?(:A) && @comparison.state == :error
            @comparison.start_load
          elsif Input.trigger?(:A) && @comparison.state == :ready
            expected_head = @comparison.remote_version&.fetch('version_id')
            resolved = CloudSaveRuntime.resolve_local_conflict(
              @slot, upload_id: @comparison_local.fetch('upload_id'),
              expected_head_known: true, expected_head_id: expected_head
            )
            close_comparison
            @status = resolved ? CloudSaveRuntime.status : Text.get(:compare_failed, error: Text.get(:compare_unknown))
          end
          false
        end

        def close_comparison
          @comparison.cancel
          @comparison = nil
          @window.visible = true if @window
          @comparison_window.visible = false if @comparison_window
          false
        end

        def update_comparison_graphics
          @comparison.update
          ready = @comparison.state == :ready
          local = @comparison.local_version || @comparison_fallback if ready
          @comparison_local_label.text = comparison_label(:compare_local, local)
          @comparison_remote_label.text = comparison_label(:compare_remote, ready ? @comparison.remote_version : nil)
          render_comparison_version(@comparison_local_texts, local) if @comparison_local_texts
          render_comparison_version(@comparison_remote_texts, ready ? @comparison.remote_version : nil) if
            @comparison_remote_texts
          @comparison_status.multiline_text = if @comparison.state == :error
                                               Text.get(:compare_failed, error: @comparison.error)
                                             elsif ready
                                               @comparison.remote_version ? '' : Text.get(:compare_empty)
                                             else
                                               Text.get(:compare_loading)
                                             end
          controls = if ready
                       :compare_use_local
                     elsif @comparison.state == :error
                       :compare_retry
                     else
                       :back
                     end
          @comparison_controls.text = Text.get(controls)
        end

        def comparison_label(key, version)
          id = version && version['version_id']
          id ? "#{Text.get(key)} ##{id[0, 8]}" : Text.get(key)
        end

        def local_comparison_version
          score = @comparison_local.fetch('score')
          {
            'status' => 'conflict', 'parent_version_id' => @comparison_local['parent_version_id'],
            'accepted_at' => nil, 'medals' => score.fetch('medals'),
            'species_caught' => score.fetch('species_caught'), 'play_time_seconds' => score.fetch('play_time_seconds'),
            'game_version' => @comparison_local.fetch('game_version'), 'psdk_version' => @comparison_local.fetch('psdk_version'),
            'compatibility_id' => @comparison_local.fetch('compatibility_id')
          }
        end

        def render_comparison_version(texts, version)
          unless version
            texts.each { |text| text.text = '' }
            return
          end

          parent = version['parent_version_id'] ? version['parent_version_id'][0, 8] : Text.get(:history_root)
          date = version['accepted_at'] ? version['accepted_at'][0, 10] : Text.get(:compare_unknown)
          status = version['status'] == 'conflict' ? :history_conflict : :history_accepted
          texts[0].text = "#{Text.get(status)} #{date} p#{parent}"
          texts[1].text = version_details(version)
          texts[2].text = Text.get(:compare_build, game: version['game_version'], psdk: version['psdk_version'],
                                   compat: version.fetch('compatibility_id')[0, 8])
        end

        def restore_selected_version
          @restore_authorization = GameAuthRuntime.authorization_headers
          unless @restore_authorization.is_a?(Hash) && !@restore_authorization['Authorization'].to_s.empty?
            raise CloudSaveRestorer::RestoreError, 'authenticated session required'
          end
          @restore_operation = @client.request_async(method: :get, path: '/v1/me/profile')
          @status = Text.get(:restore_checking)
        rescue CloudSaveRestorer::RestoreError, CloudSaveClient::SessionRequiredError,
               CloudSaveClient::TransportError, SystemCallError => error
          @restore_authorization = nil
          @status = Text.get(:restore_failure, error: error.message)
          @confirming_restore = false
          @screen.discard_download
        end

        def finish_restore
          finished = false
          response = @restore_operation.poll
          return unless response

          finished = true
          @restore_operation = nil
          raise CloudSaveRestorer::RestoreError, "profile HTTP #{response.status}" unless response.status.to_i.between?(200, 299)
          unless GameAuthRuntime.authorization_headers == @restore_authorization
            raise CloudSaveRestorer::RestoreError, 'session changed during restore'
          end
          account_id = JSON.parse(response.body.to_s).fetch('user_id')
          CloudSaveRuntime.restore_version(@screen.downloaded_version, slot: @slot,
                                           account_id: account_id)
          @status = Text.get(:restore_success, slot: @slot)
        rescue CloudSaveRestorer::RestoreError, CloudSaveClient::ContractError, JSON::ParserError, KeyError, IOError,
               SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
          finished = true
          @restore_operation = nil
          @status = Text.get(:restore_failure, error: error.message)
        ensure
          if finished
            @restore_authorization = nil
            @confirming_restore = false
            @screen.discard_download
          end
        end

        def navigate_slot(delta)
          slot = (@slot + delta).clamp(1, CloudSaveRuntime.maximum_restore_slot)
          return false if slot == @slot

          @screen.cancel
          @slot = slot
          @screen = CloudSaveHistoryScreen.new(@client, slot)
          @visible_offset = 0
          @status = ''
          @screen.start_load
          false
        end

        def navigate_selection(delta)
          return false unless @screen.state == :ready

          @screen.select(delta)
          maximum = [@screen.versions.length - VISIBLE_ROWS, 0].max
          @visible_offset = @screen.selected_index.clamp(0, maximum)
          false
        end

        def navigate_page(direction)
          moved = direction.negative? ? @screen.previous_page : @screen.next_page
          @visible_offset = 0 if moved
          @status = ''
          moved
        end

        def close
          @screen.cancel
          @running = false
          false
        end
      end

      class OnlineHubScene < GamePlay::BaseCleanUpdate
        def initialize
          super
          @options = []
          @selected_index = 0
          refresh_options
        end

        def update_inputs
          return close if Input.trigger?(:B)
          return move_selection(-1) if Input.trigger?(:UP)
          return move_selection(1) if Input.trigger?(:DOWN)
          open_selected_option if Input.trigger?(:A)

          true
        end

        def update_graphics
          GameAuthRuntime.update
          CloudSaveRuntime.update
          @base_ui&.update_background_animation
          refresh_options
          if @status_text && @displayed_status != hub_status
            @displayed_status = hub_status
            @status_text.multiline_text = @displayed_status
          end
          @option_texts&.each_with_index do |text, index|
            option = @options[index]
            marker = index == @selected_index ? '> ' : '  '
            text.text = option ? "#{marker}#{option[:label]}" : ''
          end
        end

        private

        def create_graphics
          create_viewport if respond_to?(:create_viewport, true)
          @base_ui = UI::GenericBase.new(@viewport, [], UI::GenericBase::DEFAULT_KEYS, hide_background_and_button: true)
          @window = UI::Window.new(@viewport, 8, 8, 304, 224)
          @title_text = @window.add_text(0, 0, 272, 16, Text.get(:hub_title))
          @status_text = @window.add_text(0, 24, 272, 16, '')
          @option_texts = 4.times.map do |index|
            @window.add_text(0, 76 + (index * 24), 272, 16, '')
          end
          @controls_text = @window.add_text(0, 186, 272, 16, Text.get(:hub_controls))
        end

        def refresh_options
          options = [{ label: Text.get(:hub_account), action: :account }]
          if authenticated?
            if CloudSaveRuntime.configured?
              options << { label: Text.get(:hub_history), action: :cloud_saves }
            end
            if CloudSaveRuntime.api_available?
              options << { label: Text.get(:hub_profile), action: :profile }
            end
          end
          if defined?(LeaderboardMenuEntry) && LeaderboardMenuEntry.transport &&
             defined?(LeaderboardScene)
            options << { label: Text.get(:hub_ranking), action: :leaderboard }
          end
          @options = options
          @selected_index = @selected_index.clamp(0, [@options.length - 1, 0].max)
        end

        def hub_status
          if GameAuthRuntime.configured? && GameAuthRuntime.status_message
            return GameAuthRuntime.status_message
          end
          if GameAuthRuntime.configured? && GameAuthRuntime.authenticated? && !GameAuthRuntime.email_verified?
            return Text.get(:hub_verify_required)
          end
          return Text.get(:hub_login_required) unless authenticated?
          return Text.get(:cloud_status, status: CloudSaveRuntime.status, hint: '') if CloudSaveRuntime.api_available?

          Text.get(:hub_public)
        end

        def authenticated?
          GameAuthRuntime.configured? && GameAuthRuntime.authenticated? && GameAuthRuntime.email_verified?
        end

        def move_selection(delta)
          @selected_index = (@selected_index + delta).clamp(0, @options.length - 1)
          false
        end

        def open_selected_option
          case @options[@selected_index][:action]
          when :account
            call_scene(GameAuthScene)
          when :cloud_saves
            call_scene(
              CloudSaveScene,
              CloudSaveRuntime.client,
              CloudSaveRuntime.local_slot,
              CloudSaveRuntime.compatibility_id,
              true
            )
          when :profile
            call_scene(PublicProfileScene, CloudSaveRuntime.client)
          when :leaderboard
            call_scene(LeaderboardScene, LeaderboardMenuEntry.transport)
          end
          refresh_options
          false
        end

        def close
          @running = false
          false
        end
      end
    end

  end
end
