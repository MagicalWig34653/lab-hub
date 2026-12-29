import type { Page } from '@playwright/test';

/** Chooses a customer in the document form the way a person does: open the list, click the name. */
export async function chooseCustomer(page: Page, name: string) {
	await page.getByTestId('invoice-contact').click();
	await page.getByTestId('customer-option').filter({ hasText: name }).first().click();
}
