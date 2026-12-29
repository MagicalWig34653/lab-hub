import type { Page } from '@playwright/test';

/** Someone has an account already: the sign-in page stays instead of leading to the setup page. */
export const alreadySetUp = (page: Page) => page.route('**/api/v1/auth/setup', (route) => route.fulfill({ json: { needed: false } }));
