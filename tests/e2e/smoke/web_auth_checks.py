"""Direct Network password and one-time code checks in headless Chrome."""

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
            type(self).auth_accepted = token in ('ABCDEF', 'abcdef', 'Test@Passw0rd-42')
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
        raise AssertionError(f'Access credential timeout: {expression}')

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
          const password = document.getElementById('authPassword');
          const button = document.getElementById('authSubmit');
          const cells = [...document.querySelectorAll('.authCode input')];
          return card.x >= 0 && card.right <= innerWidth && card.bottom <= innerHeight &&
            password.getBoundingClientRect().right <= card.right && password.getBoundingClientRect().width >= 120 &&
            button.getBoundingClientRect().right <= card.right && cells.length === 6 &&
            cells.every(cell => cell.getBoundingClientRect().width >= 44);
        })()"""), name
        assert js("getComputedStyle(document.getElementById('authPassword')).animationName === 'none'")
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
          const password = document.getElementById('authPassword');
          const button = document.getElementById('authSubmit');
          return title.textContent === 'Password or one-time code' &&
            [...card.querySelectorAll('*')].filter(e => e.checkVisibility() && e.textContent.trim() === 'Password or one-time code').length === 1 &&
            !document.querySelector('.connectionBadge').checkVisibility() &&
            !document.querySelector('.alertIcon').checkVisibility() &&
            password.type === 'password' && password.autocomplete === 'current-password' &&
            form.querySelectorAll('.authCode input').length === 6 &&
            button.textContent.trim() === 'Connect' && button.type === 'submit';
        })()"""), 'Password/one-time-code title, masked input, code cells, or button'

    def open_auth():
        handler.auth_accepted = False
        cdp.call('Page.navigate', {'url': url}, session_id=session)
        wait("document.getElementById('authForm')?.hidden === false && document.activeElement.id === 'authPassword'")

    try:
        open_auth()
        assert js("document.getElementById('authPassword').value === '' && document.getElementById('authSubmit').disabled")
        assert js("[...document.querySelectorAll('.authCode input')].every(cell => cell.value === '')")
        screen('desktop-dark-empty')

        # Masked password field + Connect button.
        type_text('Test@Passw0rd-42')
        assert js("document.getElementById('authPassword').value === 'Test@Passw0rd-42' && document.getElementById('authSubmit').disabled === false")
        js("document.getElementById('passwordForm').requestSubmit(); document.getElementById('passwordForm').requestSubmit()")
        assert handler.auth_seen.wait(5), 'Missing auth request'
        assert handler.auth_requests == ['Test@Passw0rd-42'], handler.auth_requests
        wait("document.getElementById('authForm').classList.contains('pending')")
        screen('desktop-dark-full')
        handler.auth_gate.set()
        wait("document.getElementById('authForm').hidden")

        # Restored six-cell one-time token form auto-submits on completion.
        open_auth()
        before = len(handler.auth_requests)
        js("document.getElementById('authToken').focus()")
        type_text('abcdef')
        wait("document.getElementById('authForm').hidden")
        assert handler.auth_requests[before:] == ['ABCDEF'], handler.auth_requests[before:]

        # Rejected password clears both forms, marks invalid, and restores focus.
        open_auth()
        type_text('wrong-password')
        js("document.getElementById('passwordForm').requestSubmit()")
        wait("document.getElementById('authError').hidden && document.getElementById('authForm').classList.contains('invalid')")
        assert js("document.getElementById('authPassword').value === '' && document.activeElement.id === 'authPassword' && document.getElementById('authSubmit').disabled")
        cdp.call('Emulation.setEmulatedMedia', {'features': [
            {'name': 'prefers-reduced-motion', 'value': 'no-preference'},
        ]}, session_id=session)
        assert js("getComputedStyle(document.getElementById('authPassword')).animationName === 'authShake'")
        screen('desktop-dark-error')
        type_text('ABCDEF')
        wait("document.getElementById('authForm').hidden")
        assert handler.auth_requests[-1] == 'Test@Passw0rd-42' or handler.auth_requests[-1] == 'ABCDEF'

        open_auth()
        screen('desktop-dark')
        screen('mobile-dark', 390, 844)
        with diag.lock:
            unexpected = [error for error in diag.http_errors
                          if error not in (f'HTTP 401 {url}api/status', f'HTTP 401 {url}api/auth')]
            assert not (diag.console_errors or diag.page_errors or unexpected), (
                diag.console_errors, diag.page_errors, unexpected)
        print('web_smoke.py: masked password, one-time code cells, submit, rejection, design, layout PASS')
    finally:
        handler.auth_active = False
        handler.auth_gate.set()
        cdp.call('Target.closeTarget', {'targetId': target})
        cdp.close()
