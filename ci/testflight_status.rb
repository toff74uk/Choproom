require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'uri'

# Use the same team key as Xcode; only print public build identifiers and state.
def encode(bytes)
  Base64.urlsafe_encode64(bytes, padding: false)
end

def apple_get(path, params = {})
  now = Time.now.to_i
  header = { alg: 'ES256', kid: ENV.fetch('ASC_KEY_ID'), typ: 'JWT' }
  claims = { iss: ENV.fetch('ASC_ISSUER_ID'), aud: 'appstoreconnect-v1', iat: now - 10, exp: now + 300 }
  payload = [header, claims].map { |part| encode(JSON.generate(part)) }.join('.')
  key = OpenSSL::PKey.read(File.read(ENV.fetch('KEY_PATH')))
  signature = OpenSSL::ASN1.decode(key.sign('SHA256', payload)).value.map do |integer|
    integer.value.to_s(16).rjust(64, '0')
  end.join
  uri = URI("https://api.appstoreconnect.apple.com/v1/#{path}")
  uri.query = URI.encode_www_form(params) unless params.empty?
  request = Net::HTTP::Get.new(uri)
  request['Authorization'] = "Bearer #{payload}.#{encode([signature].pack('H*'))}"
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 30) { |http| http.request(request) }
  unless response.is_a?(Net::HTTPSuccess)
    abort "App Store Connect returned HTTP #{response.code} for #{path}. Check the key’s access to this app."
  end
  JSON.parse(response.body).fetch('data')
end

bundle = ENV.fetch('BUNDLE_ID')
app = apple_get('apps', 'filter[bundleId]' => bundle, 'limit' => '1').first
unless app
  warn "No App Store Connect app record visible to this key for #{bundle}."
  matches = apple_get('apps', 'filter[name]' => 'Light Studio', 'fields[apps]' => 'name,bundleId')
  matches.select { |row| row.dig('attributes', 'name').to_s.casecmp?('Light Studio') }.each do |row|
    warn "Light Studio app record uses bundle ID: #{row.dig('attributes', 'bundleId')}"
  end
  registered = apple_get('bundleIds', 'filter[identifier]' => bundle, 'fields[bundleIds]' => 'identifier')
  abort "Developer identifier #{bundle} registered on this team: #{!registered.empty?}"
end
app_id = app.fetch('id')
puts "TestFlight: https://appstoreconnect.apple.com/apps/#{app_id}/testflight/ios"
exit if ARGV.fetch(0) == 'app'

number = ENV.fetch('BUILD_NUMBER')
40.times do |attempt|
  build = apple_get('builds', 'filter[app]' => app_id, 'filter[version]' => number, 'sort' => '-uploadedDate', 'limit' => '1').first
  if build
    state = build.fetch('attributes').fetch('processingState')
    puts "Build #{number}: #{state}"
    abort "Apple marked build #{number} #{state}." if %w[FAILED INVALID].include?(state)
    if state == 'VALID'
      detail = apple_get("builds/#{build.fetch('id')}/buildBetaDetail")
      internal = detail.fetch('attributes')['internalBuildState']
      puts "Internal testing: #{internal}"
      audience = build.dig('attributes', 'buildAudienceType')
      external = detail.dig('attributes', 'externalBuildState')
      puts "Audience: #{audience}, external testing: #{external}"
      abort "Apple marked this build as internal only." if audience == 'INTERNAL_ONLY'
      # A valid export can await beta review even when no internal group is attached.
      if audience == 'APP_STORE_ELIGIBLE'
        puts "External distribution enabled. Review and tester invitations are managed in App Store Connect."
        exit
      end
    end
  end
  sleep 30 unless attempt == 39
end
abort "Upload succeeded. Apple has not confirmed the external distribution audience for build #{number} yet. Check this build in App Store Connect before uploading again."
