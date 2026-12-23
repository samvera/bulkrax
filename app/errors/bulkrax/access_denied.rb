# frozen_string_literal: true

module Bulkrax
  # Refuses a change the importing user may not make. Where the app has
  # CanCanCan, as every Hyrax app does, it is a CanCan::AccessDenied, so
  # rescues of that error catch it too.
  class AccessDenied < (defined?(CanCan::AccessDenied) ? CanCan::AccessDenied : StandardError); end
end
