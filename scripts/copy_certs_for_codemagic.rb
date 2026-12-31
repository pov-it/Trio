# Copies the Trio certificate and profiles out of the Match repository, encrypted with a second password.
# The decrypted files stay in memory. Used by "3. Create Certificates" with codemagic_copy.
#
# Usage: ruby copy_certs_for_codemagic.rb <fastlane source> <match repository> <output folder>
require "fileutils"

fastlane, source, target = ARGV.map { |path| File.expand_path(path) }
require File.join(fastlane, "match/lib/match/encryption/encryption.rb")

old_password = ENV.fetch("MATCH_PASSWORD")
new_password = ENV.fetch("CODEMAGIC_MATCH_PASSWORD")
abort "::error::The CODEMAGIC_MATCH_PASSWORD secret is missing or shorter than 20 characters." if new_password.length < 20

certificates = Dir.glob("certs/distribution/*.{cer,p12}", base: source)
profiles = Dir.glob("profiles/appstore/AppStore_org.nightscout.#{ENV.fetch('TEAMID')}.trio*.mobileprovision", base: source)
abort "::error::Expected a certificate with its key and 4 Trio profiles, found #{certificates.count} and #{profiles.count}." if certificates.count < 2 || profiles.count != 4

encryption = Match::Encryption::MatchDataEncryption.new
(certificates + profiles).each do |file|
  begin
    data = encryption.decrypt(base64encoded_encrypted: File.read(File.join(source, file)), password: old_password)
  rescue OpenSSL::Cipher::CipherError
    abort "::error::MATCH_PASSWORD does not open the certificates."
  end
  encrypted = encryption.encrypt(data: data, password: new_password)
  abort "::error::A copy could not be read back." unless encryption.decrypt(base64encoded_encrypted: encrypted, password: new_password) == data

  FileUtils.mkdir_p(File.dirname(File.join(target, file)))
  File.write(File.join(target, file), encrypted)
end
puts "Copied #{certificates.count} certificate files and #{profiles.count} profiles"
