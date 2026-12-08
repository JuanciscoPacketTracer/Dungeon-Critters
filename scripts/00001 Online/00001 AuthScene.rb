# frozen_string_literal: true

module DungeonCritters
  module Online
    module TextInputControls
      def self.shift_pressed?
        Input::Keyboard.press?(Input::Keyboard::LShift) || Input::Keyboard.press?(Input::Keyboard::RShift)
      end
    end

    class LoginForm
      attr_reader :email, :password, :field

      def initialize
        @email = +''
        @password = +''
        @field = :email
        @submitted = false
      end

      def input(text)
        text.each_char do |char|
          case char.ord
          when 8
            current_value.chop!
          when 10, 13
            if @field == :email && !@email_only
              @field = :password
            else
              @submitted = true
            end
          else
            current_value << char if char.ord >= 32
          end
        end
      end

      def toggle_field
        return if @email_only

        @field = @field == :email ? :password : :email
      end

      def email_only=(value)
        @email_only = value
        @field = :email if value
      end

      def submit?
        @submitted
      end

      def clear_submit
        @submitted = false
      end

      def valid?
        !@email.empty? && !@password.empty?
      end

      def valid_email?
        !@email.empty?
      end

      def masked_password
        '*' * @password.length
      end

      def inspect
        "#<#{self.class} field=#{@field.inspect} email=#{@email.inspect}>"
      end

      def clear_password
        @password.clear
      end

      private

      def current_value
        @field == :email ? @email : @password
      end
    end

    class AliasForm
      attr_reader :value

      def initialize
        @value = +''
        @submitted = false
      end

      def input(text)
        text.each_char do |char|
          case char.ord
          when 8
            @value.chop!
          when 10, 13
            @submitted = true
          else
            @value << char if char.ord >= 32
          end
        end
      end

      def submit?
        @submitted
      end

      def clear_submit
        @submitted = false
      end

      def clear
        @value.clear
      end

      def replace(value)
        @value.replace(value.to_s)
      end
    end

    if defined?(GamePlay::BaseCleanUpdate)
      class GameAuthScene < GamePlay::BaseCleanUpdate
        def initialize
          super
          @form = LoginForm.new
          @alias_form = AliasForm.new
          @configured = GameAuthRuntime.configured?
          @status = configuration_status
          @authenticated = @configured && GameAuthRuntime.authenticated?
          @verification_pending = false
          @mode = !@configured ? :configuration : (@authenticated ? :profile : :login)
          @operation_pending = false
        end

        def update
          result = super
          GameAuthRuntime.update
          CloudSaveRuntime.update if defined?(CloudSaveRuntime)
          result
        end

        def update_inputs
          if Input.trigger?(:B)
            cancel
            return false
          end
          if auth_form_mode? && (text = Input.get_text)
            Input.clear
            @form.input(text)
            submit_current_action if @form.submit?
            return false
          elsif @mode == :profile && (text = Input.get_text)
            Input.clear
            @alias_form.input(text)
            submit_current_action if @alias_form.submit?
            return false
          end
          if Input.trigger?(:LEFT)
            cycle_mode(-1)
            return false
          elsif Input.trigger?(:RIGHT)
            cycle_mode(1)
            return false
          elsif Input.trigger?(:A)
            submit_current_action
            return false
          elsif auth_form_mode?
            @form.toggle_field if Input.trigger?(:UP) || Input.trigger?(:DOWN)
          end
          true
        end

        def dispose
          super
        ensure
          if @text_input_bindings
            @text_input_bindings.each { |key, bindings| Input::Keys.fetch(key).replace(bindings) }
            @text_input_bindings = nil
            Input.clear
          end
        end

        def update_graphics
          if @configured && GameAuthRuntime.requires_login? && !@operation_pending
            @authenticated = false
            @verification_pending = false
            @mode = :login
            @form.email_only = false
            @status = GameAuthRuntime.status_message.to_s
          end
          @tabs_text.text = if !@configured
                              ''
                            elsif @verification_pending
                              'Reenviar | Comprobar | Salir'
                            elsif @authenticated
                              'Perfil | Cerrar sesión'
                            else
                              'Entrar | Crear cuenta | Recuperar'
                            end if @tabs_text
          @mode_text.text = mode_label if @mode_text
          @email_text.text = if auth_form_mode?
                               "#{@form.field == :email ? '> ' : ''}Correo: #{@form.email}"
                             else
                               ''
                             end if @email_text
          @password_text.text = %i[login register].include?(@mode) ?
            "#{@form.field == :password ? '> ' : ''}Contraseña: #{@form.masked_password}" : '' if @password_text
          @alias_text.text = @mode == :profile ? "Alias: #{@alias_form.value}" : '' if @alias_text
          @status_text.multiline_text = @status if @status_text
          @navigation_text.text = @configured ? 'Izq./Der.: cambiar opción' : '' if @navigation_text
          @fields_text.text = %i[login register].include?(@mode) ? 'Arriba/Abajo: cambiar campo' : '' if @fields_text
          @back_text.text = 'Enter: continuar | Esc: volver' if @back_text
        end

        def configuration_status
          return GameAuthRuntime.configuration_message unless @configured

          GameAuthRuntime.status_message.to_s
        end

        private

        def create_graphics
          create_viewport
          @window = UI::Window.new(@viewport, 8, 8, 304, 224)
          @tabs_text = @window.add_text(0, 0, 272, 16, '')
          @mode_text = @window.add_text(0, 24, 272, 16, '')
          @email_text = @window.add_text(0, 48, 272, 16, '')
          @password_text = @window.add_text(0, 72, 272, 16, '')
          @alias_text = @window.add_text(0, 72, 272, 16, '')
          @status_text = @window.add_text(0, 96, 272, 40, '')
          @navigation_text = @window.add_text(0, 140, 272, 16, '')
          @fields_text = @window.add_text(0, 158, 272, 16, '')
          @back_text = @window.add_text(0, 176, 272, 16, '')
          if @configured
            @text_input_bindings = {}
            { B: :Escape, UP: :Up, DOWN: :Down, LEFT: :Left, RIGHT: :Right }.each do |key, scancode|
              bindings = Input::Keys.fetch(key)
              @text_input_bindings[key] = bindings.dup
              bindings.replace([Input::Keyboard::Scancode.const_get(scancode), *bindings.select(&:negative?)])
            end
            Input.clear
          end
          load_profile if @configured && @mode == :profile
        end

        def auth_form_mode?
          %i[login register recovery].include?(@mode)
        end

        def mode_label
          {
            configuration: 'Cuenta no disponible',
            login: 'Iniciar sesión',
            register: 'Crear cuenta',
            recovery: 'Recuperar acceso',
            verification: 'Reenviar correo de verificación',
            check_verification: 'Comprobar verificación',
            profile: 'Perfil y alias',
            logout: 'Cerrar sesión'
          }.fetch(@mode)
        end

        def cycle_mode(direction)
          modes = if @verification_pending
                    %i[verification check_verification logout]
                  elsif @authenticated
                    %i[profile logout]
                  else
                    %i[login register recovery]
                  end
          @form.clear_password
          current_index = modes.index(@mode) || 0
          @mode = modes[(current_index + direction) % modes.length]
          @form.email_only = @mode == :recovery
          @status = ''
          load_profile if @mode == :profile
        end

        def submit_current_action
          @form.clear_submit
          @alias_form.clear_submit
          return if @operation_pending || !@configured

          case @mode
          when :login
            return unless @form.valid?

            email = @form.email.dup
            password = @form.password.dup
            @form.clear_password
            perform_operation('Iniciando sesión...', :login, email: email, password: password) do |result|
              if result.success?
                @authenticated = true
                @mode = :profile
                @status = 'Sesión iniciada'
                load_profile
              else
                @status = operation_error(result)
              end
            end
          when :register
            return unless @form.valid?

            email = @form.email.dup
            password = @form.password.dup
            @form.clear_password
            perform_operation('Creando cuenta...', :register, email: email, password: password) do |result|
              @status = if result.success?
                          'Si el correo es válido, recibirás un enlace para verificar la cuenta.'
                        else
                          operation_error(result)
                        end
            end
          when :recovery
            return unless @form.valid_email?

            perform_operation(
              'Solicitando recuperación...', :request_password_recovery, email: @form.email.dup
            ) do |result|
              @status = if result.success?
                          'Si la cuenta existe, recibirás un enlace de recuperación.'
                        else
                          operation_error(result)
                        end
            end
          when :profile
            return if @alias_form.value.strip.empty?

            perform_operation(
              'Actualizando alias...', :set_alias, public_alias: @alias_form.value.dup
            ) do |result|
              if result.success?
                @alias_form.replace(result.value.fetch('alias'))
                @status = 'Alias actualizado'
              else
                @status = operation_error(result)
              end
            end
          when :verification
            perform_operation('Reenviando verificación...', :resend_verification) do |result|
              @status = result.success? ?
                'Revisa tu correo. El enlace vence en 30 minutos.' : operation_error(result)
            end
          when :check_verification
            load_profile
          when :logout
            start_logout
          end
        end

        def perform_operation(message, method, **arguments, &completion)
          @operation_pending = true
          @status = message
          GameAuthRuntime.public_send(method, **arguments) do |result|
            @operation_pending = false
            completion.call(result)
          end
        end

        def load_profile
          return if @operation_pending

          perform_operation('Cargando perfil...', :profile) do |result|
            if result.success?
              @verification_pending = false
              @mode = :profile
              @alias_form.replace(result.value.fetch('alias', '').to_s)
              @status = 'Puedes cambiar tu alias aquí.'
            else
              if result.error.respond_to?(:status) && result.error.status == 403
                @verification_pending = true
                @mode = :verification unless @mode == :check_verification
              end
              @status = operation_error(result)
            end
          end
        end

        def operation_error(result)
          return 'Operación cancelada' if result.cancelled?

          error = result.error
          return 'No hay conexión. El juego local sigue disponible.' if error.respond_to?(:code) &&
            error.code == :transient_error
          if error.respond_to?(:code) && error.code == :protected_storage_error
            return GameAuthRuntime.status_message || 'No se pudo guardar la sesión protegida. Inicia sesión de nuevo.'
          end

          case error.respond_to?(:status) ? error.status : nil
          when 400
            'Revisa el correo, la contraseña y el alias.'
          when 401
            'La sesión o las credenciales ya no son válidas. Inicia sesión de nuevo.'
          when 403
            'Verifica tu correo. Puedes reenviar el enlace desde aquí.'
          when 409
            'Ese alias no está disponible todavía.'
          when 429
            'Demasiados intentos. Espera antes de volver a intentarlo.'
          when 503
            'El servicio no está disponible. Inténtalo más tarde.'
          else
            'No se pudo completar la operación.'
          end
        end

        def start_logout
          perform_operation('Cerrando sesión...', :logout) do |result|
            @authenticated = GameAuthRuntime.authenticated?
            @verification_pending = false
            @mode = :login unless @authenticated
            @form.clear_password
            if result.success?
              @status = 'Sesión cerrada'
            elsif result.error.respond_to?(:code) && result.error.code == :transient_error
              @status = 'Sesión local cerrada. No se confirmó el cierre remoto.'
            else
              @status = operation_error(result)
            end
          end
        end

        def cancel
          GameAuthRuntime.cancel_pending_operations if @configured
          @form.clear_password
          @running = false
        end
      end
    end

    if defined?(::Scene_Map) && defined?(GameAuthScene)
      GameAuthRuntime.install_scene_map_hook
      ::Scene_Map.add_call_scene(:call_game_auth) { Input.trigger?(:START) }

      if defined?(Scene_Title) && defined?(UI::TitleControls)
        module AuthTitleControls
          attr_reader :account_bg

          def initialize(viewport)
            super
            @account_bg = add_sprite(160, 216, 'shader_bg')
            @account_bg.ox = @account_bg.width / 2
            @account_bg.shader = @shader
            @font_id = 20
            label = defined?(DungeonCritters::Online::Text) ? DungeonCritters::Online::Text.get(:hub_title) : 'Cuenta'
            add_text(160, 218, 0, 24, label, 1, 1, color: 9)
            self.index = @index
          end

          def index=(index)
            super
            @account_bg.visible = index == 2 if @account_bg
          end
        end

        UI::TitleControls.prepend(AuthTitleControls) unless UI::TitleControls < AuthTitleControls

        module AuthTitleScene
          def update
            result = super
            GameAuthRuntime.update
            CloudSaveRuntime.update if defined?(CloudSaveRuntime)
            result
          end

          private

          def action_a
            return super unless @title_controls&.index == 2

            scene = defined?(OnlineHubScene) ? OnlineHubScene : GameAuthScene
            call_scene(scene)
          end

          def action_up
            return super unless @title_controls&.index == 2

            play_cursor_se
            @title_controls.index = 1
          end

          def action_down
            return super unless @title_controls
            return play_buzzer_se if @title_controls.index == 2
            return super unless @title_controls.index == 1

            play_cursor_se
            @title_controls.index = 2
          end

          public

          def update_mouse(moved)
            controls = @title_controls
            return super unless controls&.account_bg

            if moved
              selection = if controls.play_bg.mouse_in?
                            0
                          elsif controls.credit_bg.mouse_in?
                            1
                          elsif controls.account_bg.mouse_in?
                            2
                          end
              if selection && controls.index != selection
                play_cursor_se
                controls.index = selection
              end
              return
            end
            if Mouse.trigger?(:LEFT) && controls.account_bg.mouse_in?
              controls.index = 2
              action_a
              return
            end
            if Mouse.trigger?(:LEFT) && [
              controls.play_bg, controls.credit_bg
            ].any?(&:mouse_in?)
              action_a
              return
            end

            super
          end
        end

        Scene_Title.prepend(AuthTitleScene) unless Scene_Title < AuthTitleScene
      end

      class ::Scene_Map
        def call_game_auth
          call_scene(DungeonCritters::Online::GameAuthScene)
        end
      end

      module AuthMenuEntry
        module_function

        def open(menu_scene)
          menu_scene.call_scene(GameAuthScene)
        end

        def register_with(menu_class)
          entry = self
          menu_class.class_eval do
            define_method(:open_game_auth) { entry.open(self) }
          end
          menu_class.register_button(:open_game_auth) { true }
          if defined?(UI::GameAuthMenuButton)
            index = menu_class::ACTION_LIST.index(:open_game_auth)
            menu_class.register_button_overwrite(index) { UI::GameAuthMenuButton } if index
          end
        end
      end

      if defined?(GamePlay::Menu) && defined?(GameAuthScene)
        if defined?(UI::PSDKMenuButtonBase) && !defined?(UI::GameAuthMenuButton)
          class UI::GameAuthMenuButton < UI::PSDKMenuButtonBase
            private

            def text
              'Cuenta'
            end

            def icon_index
              3
            end
          end
        end
        AuthMenuEntry.register_with(GamePlay::Menu)
      end
    end
  end
end
