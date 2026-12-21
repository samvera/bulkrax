# frozen_string_literal: true

module EnvHelpers
  def stub_env(name, value)
    # Each call re-stubs every variable stubbed so far, since a later and_call_original would otherwise shadow them
    (@stubbed_env ||= {})[name] = value
    allow(ENV).to receive(:[]).and_call_original
    @stubbed_env.each { |stubbed, stubbed_value| allow(ENV).to receive(:[]).with(stubbed).and_return(stubbed_value) }
  end
end

RSpec.configure do |config|
  config.include EnvHelpers
end
