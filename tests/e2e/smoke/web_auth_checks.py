"""Direct Network access code/password checks in headless Chrome."""

import base64
import json
import os
import threading
import time
from pathlib import Path

from .cdp import CDPClient
from .web_harness import Diagnostics, SmokeHTTPHandler


class AuthSmokeHTTPHandler(SmokeHTTPHandler):
    auth_active = False
    auth_accepted = False
    auth_requests = []
    auth_gate = threading.Event()
    auth_seen = threading.Event()

    def do_GET(self):
        if self.path == '/api/status' and self.auth_active and not self.auth_accepted:
            self._send_json({'authRequired': True}, 401)
            return
        super().do_GET()

    def do_POST(self):
        if self.path == '/api/auth':
            body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            token = body['token']
            self.auth_requests.append(token)
            self.auth_seen.set()
            self.auth_gate.wait(10)
            type(self).auth_accepted = token in ('ABCDEF', 'abcdef', 'Test@Passw0rd-42', 'abcdef0123456789' * 4)
            self._send_json({} if self.auth_accepted else {'error': 'Invalid access token'},
                            200 if self.auth_accepted else 401)
            return
        super().do_POST()


def run_auth_checks(ws_url, url, handler):
    handler.auth_active = True
    handler.auth_gate.clear()
    handler.auth_seen.clear()
    cdp = CDPClient(ws_url, timeout=15, handshake_timeout=15)
    target = cdp.call('Target.createTarget', {'url': 'about:blank'})['targetId']
    session = cdp.call('Target.attachToTarget', {'targetId': target, 'flatten': True})['sessionId']
    cdp.call('Page.enable', session_id=session)
    diag = Diagnostics()
    cdp.on_event(diag.handle_event)
    cdp.call('Runtime.enable', session_id=session)
    cdp.call('Network.enable', session_id=session)

    def js(expression):
        return cdp.evaluate(expression, session)

    def wait(expression):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if js(expression):
                return
            time.sleep(.03)
        raise AssertionError(f'Access code timeout: {expression}')

    def type_text(text):
        for char in text:
            cdp.call('Input.insertText', {'text': char}, session_id=session)

    def screen(name, width=1280, height=800):
        cdp.call('Emulation.setDeviceMetricsOverride', {
            'width': width, 'height': height, 'deviceScaleFactor': 1, 'mobile': width < 500,
        }, session_id=session)
        cdp.call('Emulation.setEmulatedMedia', {'features': [
            {'name': 'prefers-color-scheme', 'value': 'dark'},
            {'name': 'prefers-reduced-motion', 'value': 'reduce'},
        ]}, session_id=session)
        js('document.fonts.ready.then(() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))))')
        assert js("""(() => {
          const card = document.querySelector('.connectionCard').getBoundingClientRect();
          const input = document.getElementById('authToken').getBoundingClientRect();
          const button = document.getElementById('authSubmit').getBoundingClientRect();
          return card.x >= 0 && card.right <= innerWidth && card.bottom <= innerHeight &&
            input.x >= card.x && input.right <= card.right && input.width >= 120 && input.height >= 44 &&
            button.right <= card.right && button.height >= 44;
        })()"""), name
        assert js("getComputedStyle(document.getElementById('authToken')).animationName === 'none'")
        auth_design()
        folder = os.environ.get('WEB_SMOKE_SCREEN_DIR')
        if folder and name in ('desktop-dark', 'desktop-dark-error', 'mobile-dark'):
            path = Path(folder)
            path.mkdir(parents=True, exist_ok=True)
            data = cdp.call('Page.captureScreenshot', {'format': 'png'}, session_id=session)['data']
            (path / (name + '.png')).write_bytes(base64.b64decode(data))

    def auth_design():
        assert js("""(() => {
          const title = document.getElementById('connectionTitle');
          const card = document.querySelector('.connectionCard');
          const form = document.getElementById('authForm');
          const input = document.getElementById('authToken');
          const button = document.getElementById('authSubmit');
          return title.textContent === 'Access code or password' &&
            [...card.querySelectorAll('*')].filter(e => e.checkVisibility() && e.textContent.trim() === 'Access code or password').length === 1 &&
            !document.querySelector('.connectionBadge').checkVisibility() &&
            !document.querySelector('.alertIcon').checkVisibility() &&
            form.querySelectorAll('input').length === 1 &&
            input.classList.contains('authInput') && input.getAttribute('aria-describedby') === 'connectionTitle authError' &&
            button.textContent.trim() === 'Connect' && button.type === 'submit';
        })()"""), 'Access code/password title, single input, button, or accessible label'

    def open_auth():
        handler.auth_accepted = False
        cdp.call('Page.navigate', {'url': url}, session_id=session)
        wait("document.getElementById('authForm')?.hidden === false && document.activeElement.id === 'authToken'")

    try:
        open_auth()
        assert js("document.getElementById('authToken').value === '' && document.getElementById('authSubmit').disabled")
        screen('desktop-dark-empty')
        type_text('ab')
        assert js("document.getElementById('authToken').value === 'ab' && document.getElementById('authSubmit').disabled === false")
        screen('desktop-dark-partial')
        js("document.getElementById('authForm').reset()")
        type_text('abcdef')
        js("document.getElementById('authForm').requestSubmit(); document.getElementById('authForm').requestSubmit()")
        assert handler.auth_seen.wait(5), 'Missing auth request'
        assert handler.auth_requests == ['abcdef'], handler.auth_requests
        wait("document.getElementById('authForm').classList.contains('pending')")
        screen('desktop-dark-full')
        handler.auth_gate.set()
        wait("document.getElementById('authForm').hidden")

        # A persistent password of arbitrary length uses the same single field.
        open_auth()
        before = len(handler.auth_requests)
        type_text('Test@Passw0rd-42')
        js("document.getElementById('authForm').requestSubmit()")
        wait("document.getElementById('authForm').hidden")
        assert handler.auth_requests[before:] == ['Test@Passw0rd-42'], handler.auth_requests[before:]

        # Rejected credentials clear the input and show the invalid state.
        open_auth()
        type_text('xxxxxx')
        js("document.getElementById('authForm').requestSubmit()")
        wait("document.getElementById('authError').hidden && document.getElementById('authForm').classList.contains('invalid')")
        assert js("document.getElementById('authToken').value === '' && document.activeElement.id === 'authToken' && document.getElementById('authSubmit').disabled")
        cdp.call('Emulation.setEmulatedMedia', {'features': [
            {'name': 'prefers-reduced-motion', 'value': 'no-preference'},
        ]}, session_id=session)
        assert js("getComputedStyle(document.getElementById('authToken')).animationName === 'authShake'")
        screen('desktop-dark-error')
        type_text('ABCDEF')
        wait("document.getElementById('authForm').hidden")
        assert handler.auth_requests[-1] == 'ABCDEF', handler.auth_requests[-1]

        open_auth()
        type_text('abc')
        screen('desktop-dark')
        screen('mobile-dark', 390, 844)
        with diag.lock:
            unexpected = [error for error in diag.http_errors
                          if error not in (f'HTTP 401 {url}api/status', f'HTTP 401 {url}api/auth')]
            assert not (diag.console_errors or diag.page_errors or unexpected), (
                diag.console_errors, diag.page_errors, unexpected)
        print('web_smoke.py: single access code/password input, submit, password length, rejection, design, layout PASS')
    finally:
        handler.auth_active = False
        handler.auth_gate.set()
        cdp.call('Target.closeTarget', {'targetId': target})
        cdp.close()
