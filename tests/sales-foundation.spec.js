const { test, expect } = require('@playwright/test');

async function signIn(page) {
  await page.locator('form[data-form=signin] button.btn').click();
  await expect(page.locator('header h1')).toHaveText('Jobs');
}

test('owner can assign a rep and manage invites', async ({ page }) => {
  await page.goto('/contractor/?demo=1');
  await signIn(page);
  await page.getByRole('button', { name: 'Customers' }).click();
  await page.getByRole('button', { name: /Sample Homeowner/ }).click();
  await page.locator('#rep').selectOption({ label: 'Sam Seller (Salesman)' });
  await page.getByRole('button', { name: 'Save rep' }).click();
  await expect(page.getByText('Rep saved.')).toBeVisible();
  await expect(page.getByText('Now: Sam Seller.')).toBeVisible();

  await page.getByRole('button', { name: 'Account' }).click();
  await expect(page.getByRole('heading', { name: 'Subscription' })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Team' })).toBeVisible();
  await page.locator('#ir').selectOption('salesman');
  await page.getByRole('button', { name: 'Create invite link' }).click();
  await expect(page.getByText('Invite created.')).toBeVisible();
  await expect(page.getByText('Subbit does not email this. Send the link yourself.').first()).toBeVisible();
  await page.getByRole('button', { name: 'Jobs' }).click();
  await page.getByRole('button', { name: /Siding and gutters/ }).click();
  await expect(page.getByText('Subcontractor pay', { exact: true })).toBeVisible();
});

test('salesman demo hides pay, billing, team, and other reps', async ({ page }) => {
  await page.goto('/contractor/?demo=1&role=salesman');
  await signIn(page);
  await expect(page.getByRole('button', { name: 'Subcontractors' })).toHaveCount(0);
  await page.getByRole('button', { name: 'Customers' }).click();
  await expect(page.getByText('Test Property Group')).toBeVisible();
  await expect(page.getByText('Sample Homeowner')).toHaveCount(0);
  await expect(page.getByText('Other Rep Customer')).toHaveCount(0);

  await page.getByRole('button', { name: 'Jobs' }).click();
  await expect(page.getByText('Siding and gutters')).toHaveCount(0);
  await page.getByRole('button', { name: /Soffit and fascia/ }).click();
  await expect(page.getByText('Contract', { exact: true })).toBeVisible();
  await expect(page.getByText('$2,400')).toBeVisible();
  await expect(page.getByText('Subcontractor pay', { exact: true })).toHaveCount(0);
  await expect(page.getByText('$880')).toHaveCount(0);
  await expect(page.getByText('Invoice')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Delete job' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: '+ Send work to a subcontractor' })).toHaveCount(0);

  await page.getByRole('button', { name: 'Account' }).click();
  await expect(page.getByRole('heading', { name: 'Subscription' })).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'Team' })).toHaveCount(0);
  await expect(page.getByText('Billing, company settings, the team, and subcontractor pay stay with the owner and managers.')).toBeVisible();
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});

test('an invalid invite is refused before an account is created', async ({ page }) => {
  await page.goto('/contractor/?demo=1&join=NOTACODE');
  await expect(page.getByRole('heading', { name: 'Join your company' })).toBeVisible();
  await page.locator('#dn').fill('Pat Example');
  await page.getByRole('button', { name: 'Join my company' }).click();
  await expect(page.getByText('That invite was not found, was already used, or has expired.')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Join your company' })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Check your email' })).toHaveCount(0);
  await expect(page.locator('header h1')).toHaveCount(0);
});

test('invite link opens the join screen and does not send mail', async ({ page }) => {
  await page.goto('/contractor/?demo=1&join=DEMOJOIN01');
  await expect(page.getByRole('heading', { name: 'Join Demo General Contracting' })).toBeVisible();
  await expect(page.getByText('invited as salesman')).toBeVisible();
  await expect(page.getByText('Subbit does not email this.')).toBeVisible();
});
