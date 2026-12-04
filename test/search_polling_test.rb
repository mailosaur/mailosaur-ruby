require 'mailosaur'
require 'test/unit'
require 'shoulda/context'

module Mailosaur
  class SearchPollingTest < Test::Unit::TestCase
    def stub_messages(delay_header)
      stubs = Faraday::Adapter::Test::Stubs.new
      polls = 0
      stubs.post('/api/messages/search') do
        polls += 1
        headers = delay_header ? { 'x-ms-delay' => delay_header } : {}
        items = polls == 1 ? [] : [{ 'id' => 'message1', 'received' => '2026-01-01T00:00:00Z' }]
        [200, headers, { 'items' => items }.to_json]
      end

      conn = Faraday.new('https://mailosaur.com/') { |f| f.adapter :test, stubs }
      messages = Messages.new(conn, ->(response) { flunk("Unexpected HTTP #{response.status}") })
      sleeps = []
      messages.define_singleton_method(:sleep) { |seconds| sleeps << seconds }
      [messages, sleeps]
    end

    def search(messages, timeout: 10_000)
      messages.search('abcd1234', Mailosaur::Models::SearchCriteria.new, timeout: timeout)
    end

    should 'wait 1 second when the delay header is under a second' do
      messages, sleeps = stub_messages('500')
      search(messages)
      assert_equal([1.0], sleeps)
    end

    should 'wait the delay header in fractional seconds when it is over a second' do
      messages, sleeps = stub_messages('1500')
      search(messages)
      assert_equal([1.5], sleeps)
    end

    should 'wait 1 second when there is no delay header' do
      messages, sleeps = stub_messages(nil)
      search(messages)
      assert_equal([1.0], sleeps)
    end

    should 'time out when the minimum wait would exceed the timeout' do
      messages, sleeps = stub_messages('500')
      error = assert_raise(Mailosaur::MailosaurError) { search(messages, timeout: 800) }
      assert_equal('search_timeout', error.error_type)
      assert_empty(sleeps)
    end
  end
end
