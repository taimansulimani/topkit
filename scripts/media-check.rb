#!/usr/bin/env ruby
# frozen_string_literal: true

# Lists App Store, site and README media that may be out of date.
#
# Reads media/manifest.yaml and, for each asset, reports:
#   - text gone: a string the asset shows is no longer in Topkit/ (as a Swift string
#     literal, or as the en-GB value of a Localizable.xcstrings key still used in Swift)
#   - source changed: files that draw the asset changed since the commit it was made from
#
# It is a note, not a gate: it always exits 0.
#
# Usage:
#   scripts/media-check.rb                 # check the working tree
#   scripts/media-check.rb --ref origin/main
#   scripts/media-check.rb --manifest path/to/manifest.yaml
#   scripts/media-check.rb --findings-json out.json --comment-md out.md

require 'json'
require 'net/http'
require 'open3'
require 'optparse'
require 'uri'
require 'yaml'

REPO_ROOT = File.expand_path('..', __dir__)
SOURCE_DIR = 'Topkit'
STRINGS_FILE = 'Topkit/Localizable.xcstrings'
COMMENT_MARKER = '<!-- topkit-media-check -->'

options = {
  manifest: File.join(REPO_ROOT, 'media/manifest.yaml'),
  ref: nil,
  findings_json: nil,
  comment_md: nil
}
OptionParser.new do |o|
  o.banner = 'Usage: scripts/media-check.rb [--ref REF] [--manifest FILE] [--findings-json FILE] [--comment-md FILE]'
  o.on('--ref REF', 'Check the code at REF instead of the working tree') { |v| options[:ref] = v }
  o.on('--manifest FILE', 'Manifest to read') { |v| options[:manifest] = v }
  o.on('--findings-json FILE', 'Write machine-readable findings to FILE') { |v| options[:findings_json] = v }
  o.on('--comment-md FILE', 'Write the sticky PR comment body to FILE') { |v| options[:comment_md] = v }
end.parse!

def git(*args)
  out, _err, status = Open3.capture3('git', '-C', REPO_ROOT, *args)
  [out, status.success?]
end

def write_outputs(report, options)
  if options[:findings_json]
    File.write(options[:findings_json], JSON.pretty_generate(report) + "\n")
  end
  return unless options[:comment_md]

  File.write(options[:comment_md], comment_markdown(report))
end

def comment_markdown(report)
  lines = [COMMENT_MARKER, '']
  if report['stale']
    lines << '**Media check** — note only, does not block merge.'
    lines << ''
    lines << "#{report['stale_count']} of #{report['total']} assets may be out of date" \
             " against `#{report['ref']}`."
    lines << ''
    lines << 'A merge agent should treat these as **Required** before a store release' \
             ' (or remake them in this PR if the change is meant to show on screen).'
    lines << ''
    report['assets'].each do |asset|
      lines << "### `#{asset['id']}`"
      unless asset['used_in'].empty?
        lines << "Used in: #{asset['used_in'].join('; ')}"
      end
      asset['reasons'].each do |reason|
        first, *rest = reason.split("\n")
        lines << "- #{first.to_s.strip}"
        rest.each do |line|
          stripped = line.strip
          lines << "  - #{stripped}" unless stripped.empty?
        end
      end
      lines << ''
    end
    lines << 'Remake: `media/build.rb <id> --capture --install` (see `media/stage/README.md`).'
    lines << 'List: `media/manifest.yaml`. Re-run: `scripts/media-check.rb`.'
  else
    lines << '**Media check** — all assets match'\
             " `#{report['ref']}` (#{report['total']} checked). Note only; does not block merge."
  end
  lines.join("\n") + "\n"
end

def github_api(method, path, token, body = nil)
  uri = URI("https://api.github.com#{path}")
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  request = case method
            when :get then Net::HTTP::Get.new(uri)
            when :post then Net::HTTP::Post.new(uri)
            when :patch then Net::HTTP::Patch.new(uri)
            when :delete then Net::HTTP::Delete.new(uri)
            else
              raise "unsupported method #{method}"
            end
  request['Authorization'] = "Bearer #{token}"
  request['Accept'] = 'application/vnd.github+json'
  request['X-GitHub-Api-Version'] = '2022-11-28'
  request['User-Agent'] = 'topkit-media-check'
  request['Content-Type'] = 'application/json' if body
  request.body = JSON.generate(body) if body
  response = http.request(request)
  parsed = response.body.to_s.empty? ? nil : JSON.parse(response.body)
  [response.code.to_i, parsed]
rescue StandardError => e
  [0, { 'message' => e.message }]
end

# Sticky PR comment so merge agents see stale media without opening CI logs.
# Runs only in GitHub Actions on pull_request when GITHUB_TOKEN can write comments.
def sync_github_pr_comment(report)
  return unless ENV['GITHUB_ACTIONS'] == 'true'
  return unless ENV['GITHUB_EVENT_NAME'] == 'pull_request'

  token = ENV['GITHUB_TOKEN'].to_s
  repo = ENV['GITHUB_REPOSITORY'].to_s
  event_path = ENV['GITHUB_EVENT_PATH'].to_s
  return if token.empty? || repo.empty? || event_path.empty? || !File.exist?(event_path)

  event = JSON.parse(File.read(event_path))
  number = event.dig('pull_request', 'number') || event['number']
  return unless number

  code, comments = github_api(:get, "/repos/#{repo}/issues/#{number}/comments?per_page=100", token)
  unless code == 200 && comments.is_a?(Array)
    warn "Media check: could not list PR comments (HTTP #{code}): #{comments.is_a?(Hash) ? comments['message'] : comments}"
    return
  end

  existing = comments.find { |c| c['body'].to_s.include?(COMMENT_MARKER) }
  body = comment_markdown(report)

  if report['stale']
    if existing
      code, _ = github_api(:patch, "/repos/#{repo}/issues/comments/#{existing['id']}", token, { body: body })
      warn "Media check: could not update sticky PR comment (HTTP #{code})" unless code == 200
    else
      code, _ = github_api(:post, "/repos/#{repo}/issues/#{number}/comments", token, { body: body })
      warn "Media check: could not post sticky PR comment (HTTP #{code})" unless [200, 201].include?(code)
    end
  elsif existing
    code, _ = github_api(:delete, "/repos/#{repo}/issues/comments/#{existing['id']}", token)
    warn "Media check: could not delete sticky PR comment (HTTP #{code})" unless [200, 204].include?(code)
  end
end

def emit_actions_annotation(report)
  return unless ENV['GITHUB_ACTIONS'] == 'true'

  if report['stale']
    ids = report['assets'].map { |a| a['id'] }.join(', ')
    msg = "#{report['stale_count']} of #{report['total']} media assets may be out of date (#{ids}). " \
          'See the sticky PR comment / job summary. Note only — does not block merge.'
    puts "::warning title=Media check::#{msg}"
  else
    puts "::notice title=Media check::All #{report['total']} media assets match #{report['ref']}."
  end
end

def finish(report, options)
  write_outputs(report, options)
  emit_actions_annotation(report)
  sync_github_pr_comment(report)
end

def note_and_exit(message, options, report)
  puts "Media check: #{message}"
  finish(report, options)
  exit 0
end

empty_report = lambda do |ref_label, total = 0|
  {
    'stale' => false,
    'stale_count' => 0,
    'total' => total,
    'ref' => ref_label,
    'assets' => []
  }
end

begin
  manifest = YAML.safe_load(File.read(options[:manifest]))
rescue StandardError => e
  note_and_exit(
    "could not read #{options[:manifest]}: #{e.message}",
    options,
    empty_report.call(options[:ref] || 'the working tree')
  )
end

ref = options[:ref]
if ref && !git('rev-parse', '--verify', '--quiet', "#{ref}^{commit}")[1]
  note_and_exit("#{ref} is not a commit in this clone", options, empty_report.call(ref))
end
head_label = ref || 'the working tree'

# Does `"text"` appear as a whole string literal anywhere under Topkit/?
def literal_in_source?(text, ref)
  needle = "\"#{text}\""
  args = ['grep', '-q', '-F', '-e', needle]
  args << ref if ref
  args += ['--', "#{SOURCE_DIR}/*.swift"]
  git(*args)[1]
end

def load_strings(ref)
  raw = if ref
          git('show', "#{ref}:#{STRINGS_FILE}")[0]
        else
          path = File.join(REPO_ROOT, STRINGS_FILE)
          File.exist?(path) ? File.read(path) : ''
        end
  JSON.parse(raw).fetch('strings', {})
rescue JSON::ParserError
  {}
end

# en-GB value => source keys, e.g. "Pick Colour" => ["Pick Color"].
def en_gb_keys(strings)
  map = Hash.new { |h, k| h[k] = [] }
  strings.each do |key, entry|
    unit = entry.dig('localizations', 'en-GB', 'stringUnit')
    map[unit['value']] << key if unit && unit['value']
  end
  map
end

strings_by_value = en_gb_keys(load_strings(ref))
literal_cache = {}
found = lambda do |text|
  literal_cache.fetch(text) do
    literal_cache[text] =
      literal_in_source?(text, ref) ||
      strings_by_value[text].any? { |key| literal_in_source?(key, ref) }
  end
end

findings = []
(manifest['assets'] || []).each do |asset|
  reasons = []

  missing = (asset['text'] || []).map(&:to_s).reject { |t| found.call(t) }
  unless missing.empty?
    reasons << "text gone: #{missing.map { |t| "\"#{t}\"" }.join(', ')} " \
               "(not in #{SOURCE_DIR}/ Swift strings or en-GB translations)"
  end

  base = asset['made_from'].to_s
  estimate = asset['made_from_is_estimate'] ? ' (made-from commit is an estimate)' : ''
  sources = (asset['sources'] || []).map { |g| ":(glob)#{g}" }
  if base.empty?
    reasons << 'no made_from commit in the manifest'
  elsif !git('rev-parse', '--verify', '--quiet', "#{base}^{commit}")[1]
    reasons << "can't compare sources: #{base} is not in this clone (shallow? fetch full history)"
  elsif !sources.empty?
    diff_args = ['diff', '--name-only', base]
    diff_args << ref if ref
    changed = git(*diff_args, '--', *sources)[0].split("\n")
    unless changed.empty?
      log_args = ['log', '--no-merges', '--format=%h %s', "#{base}..#{ref || 'HEAD'}", '--', *sources]
      commits = git(*log_args)[0].split("\n")
      lines = ["source changed since #{base}#{estimate}: #{changed.join(', ')}"]
      commits.first(8).each { |c| lines << "  #{c}" }
      lines << "  ... and #{commits.size - 8} more commits" if commits.size > 8
      lines << '  (uncommitted changes)' if commits.empty?
      reasons << lines.join("\n    ")
    end
  end

  next if reasons.empty?

  used = (asset['files'] || []).map { |f| f['used_in'] }.compact
  findings << {
    'id' => asset['id'],
    'used_in' => used,
    'reasons' => reasons
  }
end

total = (manifest['assets'] || []).size
report = {
  'stale' => !findings.empty?,
  'stale_count' => findings.size,
  'total' => total,
  'ref' => head_label,
  'assets' => findings
}

if findings.empty?
  puts "Media check: all #{total} assets match #{head_label}."
else
  puts "Media check: #{findings.size} of #{total} assets may be out of date against #{head_label}."
  puts '(A note, not a failure. Text gone = something on screen was renamed or removed;'
  puts ' source changed = look at the commits and decide. List: media/manifest.yaml)'
  findings.each do |asset|
    puts
    puts asset['id']
    puts "  used in: #{asset['used_in'].join('; ')}" unless asset['used_in'].empty?
    asset['reasons'].each { |r| puts "  - #{r}" }
  end
end

finish(report, options)
exit 0
