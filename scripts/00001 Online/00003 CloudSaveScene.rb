# frozen_string_literal: true

module DungeonCritters
  module Online
    class CloudSaveMenuEntry
      class << self
        def register_with(menu)
          menu.register_button(:open_cloud_saves) do
            CloudSaveRuntime.configured? && GameAuthRuntime.configured? && GameAuthRuntime.authenticated?
          end
          menu.prepend(MenuMethods) unless menu.ancestors.include?(MenuMethods)
        end
      end

      module MenuMethods
        def open_cloud_saves
          call_scene(
            CloudSaveScene,
            CloudSaveRuntime.client,
            CloudSaveRuntime.local_slot,
            CloudSaveRuntime.compatibility_id
          )
        end
      end
    end

    CloudSaveMenuEntry.register_with(GamePlay::Menu) if defined?(GamePlay::Menu)

    class PublicProfileMenuEntry
      class << self
        def register_with(menu)
          menu.register_button(:open_public_profile) do
            CloudSaveRuntime.api_available? && GameAuthRuntime.configured? && GameAuthRuntime.authenticated?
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
          @status = 'Consultando perfil...'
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
                  @status = 'Elige un alias público.'
                else
                  @status = 'Alias actualizado.'
                  @saving = false
                end
              end
            end
          end
          @alias_text.text = "Alias: #{@alias_name}" if @alias_text
          update_status_text
        rescue StandardError => error
          @operation = nil
          @saving = false
          @status = "No se pudo actualizar el perfil: #{error.message}"
          update_status_text
        end

        private

        def create_graphics
          create_viewport if respond_to?(:create_viewport, true)
          @window = UI::Window.new(@viewport, 16, 48, 288, 144)
          builder = @window.window_builder
          width = @window.width - builder[4] - builder[-2]
          @alias_text = @window.add_text(0, 0, width, 16, '')
          @status_text = @window.add_text(0, 24, width, 16, '')
          @window.add_text(0, 80, width, 16, 'Enter/A: guardar | Esc/B: volver')
        end

        def update_status_text
          return unless @status_text && @displayed_status != @status

          @status_text.multiline_text = @status
          @displayed_status = @status.dup
        end

        def submit_alias
          return unless @ready

          @saving = true
          @status = 'Guardando alias...'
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
          when 'alias_unavailable' then 'Ese alias ya está en uso.'
          when 'alias_change_limited' then 'El alias solo se puede cambiar una vez cada 30 días.'
          when 'email_unverified' then 'Verifica el correo antes de guardar el alias.'
          else "No se pudo actualizar el perfil (HTTP #{response.status}: #{code})."
          end
        rescue JSON::ParserError, KeyError
          "No se pudo actualizar el perfil (HTTP #{response.status})."
        end
      end

      class CloudSaveScene < GamePlay::BaseCleanUpdate
        VISIBLE_ROWS = 8

        def initialize(client, slot, compatibility_id)
          super()
          @slot = slot
          @compatibility_id = compatibility_id
          @screen = CloudSaveHistoryScreen.new(client, slot)
          @status = ''
          @confirming_restore = false
          @visible_offset = 0
        end

        def update_inputs
          return close if Input.trigger?(:B) && !@confirming_restore
          if Input.trigger?(:B) && @confirming_restore
            @screen.cancel
            @confirming_restore = false
            @status = 'Restauración cancelada.'
            return false
          end
          if !@confirming_restore && Input.trigger?(:X) &&
             CloudSaveRuntime.slot_status(@slot) == :conflict
            CloudSaveRuntime.resolve_local_conflict(@slot)
            @status = CloudSaveRuntime.status
            return false
          end
          return navigate_selection(-1) if Input.trigger?(:UP)
          return navigate_selection(1) if Input.trigger?(:DOWN)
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
          @screen.update
          if @screen.downloaded_version && !@confirming_restore
            @confirming_restore = true
            @status = 'AVISO: al cargar una partida remota, Marshal puede ejecutar código Ruby. A: confirmar; B: cancelar.'
          end
          @status_text.text = status_text if @status_text
          @slot_status_text.text = "Ranura #{@slot}: #{slot_status_label}" if @slot_status_text
          @row_texts&.each_with_index do |text, index|
            version = @screen.versions[@visible_offset + index]
            text.text = version ? version_text(version, @visible_offset + index) : ''
          end
          @controls_text.text = controls_text if @controls_text
        end

        private

        def create_graphics
          create_viewport if respond_to?(:create_viewport, true)
          @stack = UI::SpriteStack.new(@viewport)
          @status_text = @stack.add_text(8, 8, 300, 18, '')
          @slot_status_text = @stack.add_text(8, 26, 300, 18, '')
          @row_texts = VISIBLE_ROWS.times.map do |index|
            @stack.add_text(8, 48 + (index * 20), 300, 18, '')
          end
          @controls_text = @stack.add_text(8, 220, 300, 18, '')
          @screen.start_load
        end

        def status_text
          return "No se pudo consultar o descargar: #{@screen.error}" if @screen.state == :error
          return 'Consultando historial remoto...' if @screen.state == :loading && @status.empty?
          return @status unless @status.empty?
          return 'Esta ranura no tiene versiones remotas.' if @screen.versions.empty?

          "Historial #{@slot}; score declarado"
        end

        def slot_status_label
          {
            local: 'local; nube sin confirmar',
            pending: 'sincronización pendiente',
            synced: 'sincronizado',
            conflict: 'conflicto; rama local disponible',
            error: 'error; requiere atención'
          }.fetch(CloudSaveRuntime.slot_status(@slot))
        end

        def version_text(version, index)
          marker = index == @screen.selected_index ? '> ' : '  '
          parent = version['parent_version_id'] ? version['parent_version_id'][0, 8] : 'root'
          accepted_on = version['accepted_at'][0, 10]
          play_time = format_play_time(version['play_time_seconds'])
          "#{marker}#{version['status']} #{accepted_on} p#{parent} M#{version['medals']} S#{version['species_caught']} T#{play_time}"
        end

        def format_play_time(seconds)
          hours, remainder = seconds.divmod(3_600)
          minutes, seconds = remainder.divmod(60)
          format('%02d:%02d:%02d', hours, minutes, seconds)
        end

        def controls_text
          return 'A: confirmar carga remota | B: cancelar' if @confirming_restore

          controls = ['Arriba/abajo: seleccionar']
          controls << if CloudSaveRuntime.remote_restore_enabled?
                        'A: recuperar copia'
                      else
                        'A: recuperar (desactivado)'
                      end
          controls << 'X: usar rama local' if CloudSaveRuntime.slot_status(@slot) == :conflict
          controls << 'Izquierda/derecha: páginas' if @screen.has_previous_page? || @screen.has_next_page?
          controls << 'B: volver'
          controls.join(' | ')
        end

        def activate_selection
          if @confirming_restore
            restore_selected_version
          elsif !CloudSaveRuntime.remote_restore_enabled?
            @status = 'La recuperación remota está desactivada hasta completar la validación en otro Windows (#43).'
          elsif @screen.selected_version
            @screen.download_selected
            @status = ''
          end
        end

        def restore_selected_version
          destination = CloudSaveRuntime.available_restore_filename
          unless destination
            @status = 'No hay una ranura local vacía disponible para recuperar esta versión.'
            @confirming_restore = false
            return
          end

          CloudSaveRestorer.new.restore(
            @screen.downloaded_version,
            destination: destination,
            expected_compatibility_id: @compatibility_id,
            save_header: CloudSaveRuntime.save_header,
            confirmed: true
          )
          restored_slot = CloudSaveRuntime.slot_for_filename(destination)
          @status = "Copia recuperada en una nueva ranura (#{restored_slot}). Reinicia para seleccionarla."
          @confirming_restore = false
        rescue CloudSaveRestorer::RestoreError, SystemCallError => error
          @status = "No se pudo recuperar la partida: #{error.message}"
          @confirming_restore = false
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
          @stack = UI::SpriteStack.new(@viewport)
          @title_text = @stack.add_text(8, 12, 300, 24, 'Cuenta y nube')
          @status_text = @stack.add_text(8, 40, 300, 16, '')
          @option_texts = 4.times.map do |index|
            @stack.add_text(8, 88 + (index * 26), 300, 22, '')
          end
          @controls_text = @stack.add_text(8, 220, 300, 18, 'Arriba/abajo: seleccionar | A: abrir | B: volver')
        end

        def refresh_options
          options = [{ label: 'Cuenta / iniciar o cerrar sesión', action: :account }]
          if authenticated?
            if CloudSaveRuntime.configured?
              options << { label: 'Historial de nube', action: :cloud_saves }
            end
            if CloudSaveRuntime.api_available?
              options << { label: 'Perfil público', action: :profile }
            end
          end
          if defined?(LeaderboardMenuEntry) && LeaderboardMenuEntry.transport &&
             defined?(LeaderboardScene)
            options << { label: 'Ranking casual', action: :leaderboard }
          end
          @options = options
          @selected_index = @selected_index.clamp(0, [@options.length - 1, 0].max)
        end

        def hub_status
          return 'Inicia sesión para consultar tu perfil e historial.' unless authenticated?
          return "Nube: #{CloudSaveRuntime.status}" if CloudSaveRuntime.api_available?

          'El ranking público está disponible sin sesión.'
        end

        def authenticated?
          GameAuthRuntime.configured? && GameAuthRuntime.authenticated?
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
              CloudSaveRuntime.compatibility_id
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

    if defined?(UI::TitleControls)
      module OnlineTitleControls
        attr_reader :online_bg

        def initialize(viewport)
          super
          @online_bg = add_sprite(160, 216, 'shader_bg')
          @online_bg.ox = @online_bg.width / 2
          @online_bg.shader = @shader
          add_text(160, 218, 0, 24, 'Cuenta y nube', 1, 1, color: 9)
          @online_bg.visible = false
        end

        def index=(index)
          super
          @online_bg.visible = index == 2 if @online_bg
        end
      end
      UI::TitleControls.prepend(OnlineTitleControls) unless UI::TitleControls.ancestors.include?(OnlineTitleControls)
    end

    if defined?(Scene_Title)
      module OnlineTitleSceneEntry
        def update_mouse(moved)
          return unless @title_controls

          buttons = [@title_controls.play_bg, @title_controls.credit_bg, @title_controls.online_bg]
          hovered_index = buttons.index(&:mouse_in?)
          return unless hovered_index

          if moved
            if @title_controls.index != hovered_index
              play_cursor_se
              @title_controls.index = hovered_index
            end
          elsif Mouse.trigger?(:LEFT)
            @title_controls.index = hovered_index
            action_a
          end
        end

        private

        def action_a
          return call_scene(DungeonCritters::Online::OnlineHubScene) if @title_controls.index == 2

          super
        end

        def action_down
          if @title_controls.index == 1
            play_cursor_se
            @title_controls.index = 2
          elsif @title_controls.index == 2
            play_buzzer_se
          else
            super
          end
        end

        def action_up
          if @title_controls.index == 2
            play_cursor_se
            @title_controls.index = 1
          else
            super
          end
        end
      end
      Scene_Title.prepend(OnlineTitleSceneEntry) unless Scene_Title.ancestors.include?(OnlineTitleSceneEntry)
    end
  end
end
