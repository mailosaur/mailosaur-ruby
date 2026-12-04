require 'mailosaur'
require 'test/unit'

module Mailosaur
  class PollingTest < Test::Unit::TestCase
    MAX_REQUESTS = 20
    EMPTY = [200, { 'items' => [] }.to_json].freeze
    MATCH = [200, { 'items' => [{ 'id' => 'message1', 'received' => '2026-01-01T00:00:00Z' }] }.to_json].freeze
    IMAGE = "\x89PNG\r\n\x1A\n".b.freeze
    PENDING = [202, ''].freeze
    READY = [200, IMAGE].freeze

    def setup
      @waits = []
      @requests = 0
    end

    def fake_connection(method, path, header, script)
      stubs = Faraday::Adapter::Test::Stubs.new
      stubs.public_send(method, path) do
        @requests += 1
        flunk("The fake API received more than #{MAX_REQUESTS} requests, so polling did not stop") if @requests > MAX_REQUESTS
        status, body, own_header = script[[@requests - 1, script.length - 1].min]
        delay = own_header || header
        [status, delay ? { 'x-ms-delay' => delay } : {}, body]
      end
      Faraday.new('https://mailosaur.com/') { |f| f.adapter :test, stubs }
    end

    def with_fake_time(operations)
      waits = @waits
      clock = 0.0
      operations.define_singleton_method(:sleep) do |seconds|
        waits << (seconds * 1000).round
        clock += seconds
      end
      operations.define_singleton_method(:now) { clock }
      operations
    end

    def handle_http_error
      ->(response) { raise "Unexpected HTTP status #{response.status}" }
    end

    def search(header, script, timeout: 60_000)
      conn = fake_connection(:post, '/api/messages/search', header, script)
      messages = with_fake_time(Messages.new(conn, handle_http_error))
      messages.search('abcd1234', Models::SearchCriteria.new, timeout: timeout)
    end

    def get_preview(header, script)
      conn = fake_connection(:get, '/api/files/screenshots/preview1', header, script)
      files = with_fake_time(Files.new(conn, handle_http_error))
      files.get_preview('preview1')
    end

    def error_type
      yield
      nil
    rescue MailosaurError => e
      e.error_type
    end

    test 'search waits 1000 ms when there is no delay header' do
      result = search(nil, [EMPTY, MATCH])
      assert_equal([1000], @waits)
      assert_equal(2, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search uses each listed delay in turn, then repeats the last' do
      result = search('1000,2000,3000', [EMPTY, EMPTY, EMPTY, EMPTY, MATCH])
      assert_equal([1000, 2000, 3000, 3000], @waits)
      assert_equal(5, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search treats a delay that is not a number as 1000 ms' do
      result = search('abc,,+500,-500,1500', [EMPTY, EMPTY, EMPTY, EMPTY, EMPTY, MATCH])
      assert_equal([1000, 1000, 1000, 1000, 1500], @waits)
      assert_equal(6, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search reads the delay from the latest response' do
      result = search(nil, [EMPTY + ['500'], EMPTY + ['1500'], MATCH])
      assert_equal([500, 1500], @waits)
      assert_equal(3, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search throws a timeout error when nothing matches in time' do
      # 700 + 1500 would pass the 2000 ms timeout, so polling stops. Counting elapsed time
      # in whole seconds, or checking only after the timeout has passed, would wait again.
      type = error_type { search('700,1500', [EMPTY], timeout: 2000) }
      assert_equal([700], @waits)
      assert_equal(2, @requests)
      assert_equal('search_timeout', type)
    end

    test 'preview waits 1000 ms when there is no delay header' do
      result = get_preview(nil, [PENDING, READY])
      assert_equal([1000], @waits)
      assert_equal(2, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview uses each listed delay in turn, then repeats the last' do
      result = get_preview('1000,2000,3000', [PENDING, PENDING, PENDING, PENDING, READY])
      assert_equal([1000, 2000, 3000, 3000], @waits)
      assert_equal(5, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview reads the delay from the latest response' do
      result = get_preview(nil, [PENDING + ['500'], PENDING + ['1500'], READY])
      assert_equal([500, 1500], @waits)
      assert_equal(3, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview throws a timeout error when the preview is not ready in time' do
      # 60700 + 59500 would pass the fixed 120000 ms preview timeout, so polling stops. Counting
      # elapsed time in whole seconds, or checking only after the timeout has passed, would wait again.
      type = error_type { get_preview('60700,59500', [PENDING]) }
      assert_equal([60_700], @waits)
      assert_equal(2, @requests)
      assert_equal('preview_timeout', type)
    end
  end
end
