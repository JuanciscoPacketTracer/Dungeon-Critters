# frozen_string_literal: true

module DungeonCritters
  module Online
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
            if @field == :email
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
        @field = @field == :email ? :password : :email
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

    if defined?(GamePlay::BaseCleanUpdate)
      class GameAuthScene < GamePlay::BaseCleanUpdate
        def initialize
          super
          @form = LoginForm.new
          @configured = GameAuthRuntime.configured?
          @status = configuration_status
          @mode = if !@configured
                     :configuration
                   elsif GameAuthRuntime.authenticated?
                     :logout
                   else
                     :login
                   end
          @operation_pending = false
        end

        def update
          result = super
          GameAuthRuntime.update
          CloudSaveRuntime.update if defined?(CloudSaveRuntime)
          result
        end

        def update_inputs
          if (text = Input.get_text)
            Input.clear
            @form.input(text) if %i[login register].include?(@mode) && !@operation_pending
          end
          if Input.trigger?(:B)
            cancel
            return false
          end
          if Input.trigger?(:X) && defined?(CloudSaveRuntime) && CloudSaveRuntime.configured?
            CloudSaveRuntime.retry_pending
          end
          if %i[login register].include?(@mode)
            toggle_mode if Input.trigger?(:Y) && !@operation_pending
            @form.toggle_field if Input.trigger?(:UP) || Input.trigger?(:DOWN)
            @mode == :register ? submit_registration : submit_login if @form.submit?
          elsif @mode == :logout && Input.trigger?(:A)
            start_logout
          end
          true
        end

        def update_graphics
          if @configured && @mode == :logout && GameAuthRuntime.requires_login? && !@operation_pending
            @mode = :login
            @status = GameAuthRuntime.status_message.to_s
          end
          @email_text.text = "Correo: #{@form.email}" if @email_text
          @password_text.text = "Contraseña: #{@form.masked_password}" if @password_text
          @mode_text.text = @mode == :register ? 'Registro (Y: iniciar sesión)' : 'Inicio de sesión (Y: registro)' if @mode_text
          @status_text.text = @status if @status_text
          if @cloud_status_text && defined?(CloudSaveRuntime) && CloudSaveRuntime.api_available?
            retry_hint = CloudSaveRuntime.configured? ? ' (X: reintentar)' : ''
            @cloud_status_text.text = "Nube: #{CloudSaveRuntime.status}#{retry_hint}"
          end
        end

        def configuration_status
          return GameAuthRuntime.configuration_message unless @configured

          GameAuthRuntime.status_message.to_s
        end

        private

        def create_graphics
          create_viewport
          @window = UI::Window.new(@viewport, 16, 48, 288, 144)
          @mode_text = @window.add_text(8, 0, 272, 16, '') if @configured && @mode != :logout
          @email_text = @window.add_text(8, 24, 272, 16, '')
          @password_text = @window.add_text(8, 48, 272, 16, '')
          @status_text = @window.add_text(8, 72, 272, 40, '')
          @cloud_status_text = @window.add_text(8, 120, 272, 16, '')
          Input.open_virtual_keyboard if @configured
        end

        def toggle_mode
          @mode = @mode == :login ? :register : :login
          @form.clear_password
          @form.clear_submit
          @status = @mode == :register ? 'Contraseña de al menos 12 caracteres.' : 'Introduce correo y contraseña.'
        end

        def submit_registration
          @form.clear_submit
          return if @operation_pending
          unless @form.valid? && @form.password.length >= 12
            @status = 'Introduce correo y contraseña de al menos 12 caracteres.'
            return
          end

          email = @form.email.dup
          password = @form.password.dup
          @form.clear_password
          @operation_pending = true
          @status = 'Creando cuenta...'
          GameAuthRuntime.register(email: email, password: password) do |result|
            @operation_pending = false
            if result.success?
              @mode = :login
              @status = 'Revisa tu correo y verifica la cuenta antes de iniciar sesión.'
            elsif result.cancelled?
              @status = 'Registro cancelado; revisa tu correo antes de reintentar.'
            elsif result.error.status == 409
              @status = 'No se pudo crear la cuenta. Comprueba el correo o inicia sesión.'
            else
              @status = 'No se confirmó el registro. Revisa tu correo antes de reintentar.'
            end
          end
        end

        def submit_login
          @form.clear_submit
          return if @operation_pending || !@form.valid?

          email = @form.email.dup
          password = @form.password.dup
          @form.clear_password
          @operation_pending = true
          @status = 'Iniciando sesión...'
          GameAuthRuntime.login(email: email, password: password) do |result|
            @operation_pending = false
            @status = if result.success?
                        'Sesión iniciada'
                      elsif result.cancelled?
                        'Operación cancelada'
                      else
                        'No se pudo iniciar sesión'
                      end
            @running = false if result.success?
          end
        end

        def start_logout
          return if @operation_pending

          @operation_pending = true
          @status = 'Cerrando sesión...'
          GameAuthRuntime.logout do |result|
            @operation_pending = false
            @status = result.success? ? 'Sesión cerrada' : 'No se pudo cerrar sesión'
            @running = false if result.success?
          end
        end

        def cancel
          GameAuthRuntime.cancel_pending_operations
          @form.clear_password
          Input.close_virtual_keyboard
          @running = false
        end
      end
    end

    if defined?(Scene_Map) && defined?(GameAuthScene)
      GameAuthRuntime.install_scene_map_hook
      Scene_Map.add_call_scene(:call_game_auth) { Input.trigger?(:START) }

      class Scene_Map
        def call_game_auth
          call_scene(DungeonCritters::Online::GameAuthScene)
        end
      end
    end
  end
end
