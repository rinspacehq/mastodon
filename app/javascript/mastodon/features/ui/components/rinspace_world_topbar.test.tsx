import { IntlProvider } from 'react-intl';

import { MemoryRouter } from 'react-router-dom';

import {
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { RINSPACE_LOGIN_REQUEST_EVENT } from 'mastodon/utils/rinspace_login';

import { innerHref, RinspaceWorldTopbar } from './rinspace_world_topbar';

const adapterState = vi.hoisted(() => ({
  signedIn: false,
  permissions: 0,
  unreadNotifications: 0,
  identitySession: false,
  passwordAvailable: false,
}));

const startSso = vi.hoisted(() => vi.fn());
const passwordLogin = vi.hoisted(() => vi.fn());

vi.mock('mastodon/hooks/useTheme', () => ({ useTheme: () => 'light' }));

vi.mock('mastodon/identity_context', () => ({
  useIdentity: () => ({
    signedIn: adapterState.signedIn,
    permissions: adapterState.permissions,
  }),
}));

vi.mock('mastodon/services/rinspace_auth', () => ({
  completeRinspacePhoneOtp: vi.fn(),
  completeRinspacePasswordLogin: passwordLogin,
  readRinspaceIdentityEnvelope: async () => ({
    passwordLoginEnabled: adapterState.passwordAvailable,
  }),
  hasRinspaceIdentitySession: () =>
    Promise.resolve(adapterState.identitySession),
  isMainlandPhone: (phone: string) => /^1\d{10}$/.test(phone),
  normalizeMainlandPhone: (phone: string) => phone,
  RinspaceAuthError: class extends Error {},
  sendRinspacePhoneOtp: vi.fn(),
  startRinspaceSso: startSso,
}));

vi.mock('mastodon/selectors/notifications', () => ({
  selectUnreadNotificationGroupsCount: Symbol('unread-notifications'),
}));

vi.mock('mastodon/store', () => ({
  useAppSelector: () => adapterState.unreadNotifications,
}));

function renderTopbar(entry = '/explore?world=inner#latest') {
  return render(
    <IntlProvider locale='en'>
      <MemoryRouter initialEntries={[entry]}>
        <RinspaceWorldTopbar
          avatar='/avatar.png'
          displayName='Rin Reader'
          username='reader'
        />
      </MemoryRouter>
    </IntlProvider>,
  );
}

describe('RinspaceWorldTopbar', () => {
  beforeEach(() => {
    adapterState.signedIn = false;
    adapterState.permissions = 0;
    adapterState.unreadNotifications = 0;
    adapterState.identitySession = false;
    startSso.mockClear();
    passwordLogin.mockReset();
    adapterState.passwordAvailable = false;
    window.sessionStorage.clear();
    window.localStorage.clear();
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('keeps the outer presentation controls and opens sign-in in place', async () => {
    const { container } = renderTopbar();

    expect(screen.getByRole('search').classList.contains('topbar-search')).toBe(
      true,
    );
    expect(
      container.querySelector<HTMLImageElement>('.brand-mark img')?.src,
    ).toContain('/images/rinspace-mark-128.png');
    expect(
      screen.getByRole('button', { name: 'Switch to dark theme' }),
    ).toBeTruthy();
    fireEvent.click(
      screen.getByRole('button', { name: 'Switch to dark theme' }),
    );
    expect(window.localStorage.getItem('rinspace-theme-v2')).toBe('dark');
    expect(document.documentElement.dataset.colorScheme).toBe('dark');
    expect(screen.queryByRole('link', { name: 'Mine' })).toBeNull();
    expect(
      screen
        .getByRole('link', { name: 'Go to the inner-world home' })
        .getAttribute('href'),
    ).toBe('/explore?world=inner');

    fireEvent.click(screen.getByRole('button', { name: 'Sign in / Register' }));

    expect(
      await screen.findByRole('dialog', { name: 'Sign in / Register' }),
    ).toBeTruthy();
    expect(screen.getByLabelText('Phone number')).toBeTruthy();
  });

  it('opens the same phone dialog for an anonymous interaction request', async () => {
    renderTopbar('/p/123/example');

    window.dispatchEvent(new Event(RINSPACE_LOGIN_REQUEST_EVENT));

    expect(
      await screen.findByRole('dialog', { name: 'Sign in / Register' }),
    ).toBeTruthy();
    expect(screen.getByLabelText('Phone number')).toBeTruthy();
    expect(startSso).not.toHaveBeenCalled();
  });

  it('searches the real Mastodon endpoint and keeps result routes in the inner world', async () => {
    const fetchMock = vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(
        JSON.stringify({
          accounts: [
            { id: '1', acct: 'reverse', display_name: 'Reverse Engineer' },
          ],
          statuses: [],
          hashtags: [{ name: 'reverseengineering' }],
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    );
    renderTopbar();

    const search = screen.getByRole('textbox', { name: 'Search' });
    fireEvent.focus(search);
    fireEvent.change(search, {
      target: { value: 'reverse engineering' },
    });

    expect(await screen.findByText('Reverse Engineer')).toBeTruthy();
    expect(fetchMock).toHaveBeenCalledWith(
      '/api/v2/search?q=reverse+engineering&resolve=false&limit=4',
      expect.objectContaining({ credentials: 'same-origin' }),
    );
    expect(
      screen
        .getByRole('link', { name: /Reverse Engineer/ })
        .getAttribute('href'),
    ).toBe('/@reverse?world=inner');
    expect(
      screen
        .getByRole('link', { name: /#reverseengineering/ })
        .getAttribute('href'),
    ).toBe('/tags/reverseengineering?world=inner');
  });

  it('automatically uses the existing outer session and keeps the exact inner return URL', async () => {
    adapterState.identitySession = true;
    renderTopbar('/search?q=reverse%20engineering&world=inner#results');

    await waitFor(() => {
      expect(startSso).toHaveBeenCalledExactlyOnceWith(
        '/search?q=reverse+engineering&world=inner#results',
      );
    });
    expect(screen.queryByRole('dialog')).toBeNull();
  });

  it('signs in with the main account password and returns to the protected page', async () => {
    adapterState.passwordAvailable = true;
    renderTopbar(
      '/?world=inner&rinspace_login=1&rinspace_return_to=%2Fp%2F123',
    );
    fireEvent.click(
      await screen.findByRole('button', { name: 'Use password' }),
    );
    fireEvent.change(screen.getByLabelText('Phone number'), {
      target: { value: '13800138000' },
    });
    fireEvent.change(screen.getByLabelText('Password'), {
      target: { value: 'test-password' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Sign in' }));

    await waitFor(() =>
      expect(startSso).toHaveBeenCalledExactlyOnceWith('/p/123'),
    );
    expect(passwordLogin).toHaveBeenCalledExactlyOnceWith(
      '13800138000',
      'test-password',
    );
  });

  it('keeps anonymous browsing available after a recent automatic SSO attempt', async () => {
    adapterState.identitySession = true;
    window.sessionStorage.setItem(
      'rinspace-inner-auto-sso',
      String(Date.now()),
    );
    renderTopbar();
    await screen.findByRole('button', { name: 'Sign in / Register' });
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(startSso).not.toHaveBeenCalled();
    expect(screen.queryByRole('dialog')).toBeNull();
  });

  it('opens the inner-world login dialog from the no-JavaScript recovery URL', async () => {
    renderTopbar('/?world=inner#login');

    expect(
      await screen.findByRole('dialog', { name: 'Sign in / Register' }),
    ).toBeTruthy();
  });

  it('hands the recovery marker straight to SSO when the identity session exists', async () => {
    adapterState.identitySession = true;
    renderTopbar(
      '/search?q=reverse+engineering&world=inner&rinspace_login=1#results',
    );

    await waitFor(() => {
      expect(startSso).toHaveBeenCalledWith(
        '/search?q=reverse+engineering&world=inner#results',
      );
    });
    expect(
      screen.queryByRole('dialog', { name: 'Sign in / Register' }),
    ).toBeNull();
  });

  it('prefers the protected inner target when the recovery marker finds a session', async () => {
    adapterState.identitySession = true;
    renderTopbar(
      '/?world=inner&rinspace_login=1&rinspace_return_to=%2Fsettings%2Fpreferences%2Fappearance%3Fworld%3Dinner',
    );

    await waitFor(() => {
      expect(startSso).toHaveBeenCalledWith(
        '/settings/preferences/appearance?world=inner',
      );
    });
  });

  it('closes the login dialog with Escape and restores trigger focus', async () => {
    renderTopbar();
    const trigger = screen.getByRole('button', { name: 'Sign in / Register' });
    trigger.focus();
    fireEvent.click(trigger);
    await screen.findByRole('dialog', { name: 'Sign in / Register' });

    fireEvent.keyDown(document, { key: 'Escape' });

    await waitFor(() => {
      expect(
        screen.queryByRole('dialog', { name: 'Sign in / Register' }),
      ).toBeNull();
      expect(document.activeElement).toBe(trigger);
    });
  });

  it('binds the complete signed-in control order to Mastodon routes', () => {
    adapterState.signedIn = true;
    adapterState.unreadNotifications = 7;
    const { container } = renderTopbar();

    const navigation = screen.getByRole('navigation');
    const desktopControls = Array.from(
      navigation.querySelector('.topbar-desktop-actions')?.children ?? [],
      (element) => element.getAttribute('aria-label'),
    );
    expect(desktopControls).toEqual([
      'Switch to dark theme',
      'Mine',
      'Publish',
      'Notifications',
    ]);
    expect(screen.getByRole('button', { name: 'More' })).toBeTruthy();
    expect(screen.getByLabelText('Account menu')).toBeTruthy();
    expect(
      screen.getByRole('link', { name: 'Mine' }).getAttribute('href'),
    ).toBe('/home?world=inner');
    expect(screen.getByRole('button', { name: 'Publish' })).toBeTruthy();
    expect(innerHref('/publish', '', '')).toBe('/publish?world=inner');
    expect(
      screen.getByRole('link', { name: 'Notifications' }).getAttribute('href'),
    ).toBe('/notifications?world=inner');
    expect(
      screen
        .getByRole('menuitem', { name: 'Preferences' })
        .getAttribute('href'),
    ).toBe('/settings/preferences/appearance?world=inner');
    expect(screen.getByText('7')).toBeTruthy();

    fireEvent.click(screen.getByRole('button', { name: 'More' }));
    const moreMenu = container.querySelector('.rin-more-menu');
    expect(moreMenu).toBeTruthy();
    expect(
      within(moreMenu as HTMLElement)
        .getAllByRole('menuitem')
        .map((item) => item.textContent.trim()),
    ).toEqual(['Mine', 'Publish', 'Notifications7', 'Switch to dark theme']);
  });

  it('adds administration only for a role that can view the dashboard', () => {
    adapterState.signedIn = true;
    adapterState.permissions = 0x0000000000000008;
    renderTopbar();

    expect(
      screen.getByRole('link', { name: 'Administration' }).getAttribute('href'),
    ).toBe('/admin?world=inner');
  });
});
