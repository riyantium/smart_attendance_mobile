def test_response_headers_and_request_correlation(client):
    first = client.get('/health')
    second = client.get('/health')
    assert first.status_code == 200
    assert first.headers['x-content-type-options'] == 'nosniff'
    assert first.headers['x-frame-options'] == 'DENY'
    assert first.headers['cache-control'] == 'no-store'
    assert first.headers['x-request-id'] != second.headers['x-request-id']
