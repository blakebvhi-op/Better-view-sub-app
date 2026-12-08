const { test, expect } = require('@playwright/test');

async function signIn(page) {
  await page.locator('form[data-form=signin] button.btn').click();
  await expect(page.locator('header h1')).toHaveText('Jobs');
}

test('customer accepts an estimate on a phone without an account', async ({ page }) => {
  await page.goto('/estimate/?demo=1&t=DEMOEST');
  await expect(page.getByText('Demo General Contracting')).toBeVisible();
  await expect(page.getByText('Test Property Group')).toBeVisible();
  await expect(page.getByText('Vented soffit')).toBeVisible();
  await expect(page.getByText('Work as described.')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Print' })).toBeVisible();
  await expect(page.getByText(/pay|margin|subcontractor/i)).toHaveCount(0);
  const colors = await page.evaluate(() => {
    const head = document.querySelector('.head');
    const bar = document.querySelector('.bar');
    const total = document.querySelector('.total');
    const body = getComputedStyle(document.body);
    return {
      bg: body.backgroundColor,
      head: getComputedStyle(head).backgroundColor,
      bar: getComputedStyle(bar).backgroundColor,
      total: getComputedStyle(total).backgroundColor,
      link: getComputedStyle(document.querySelector('a') || head).color
    };
  });
  expect(colors.bg).toBe('rgb(238, 241, 244)');
  expect(colors.head).toBe('rgb(22, 35, 59)');
  expect(colors.bar).toBe('rgb(242, 169, 59)');
  expect(colors.total).toBe('rgb(242, 169, 59)');
  await page.locator('#nm').fill('Pat Example');
  await page.locator('#pad').click({ position: { x: 30, y: 40 } });
  await page.locator('#agree').check();
  await page.getByRole('button', { name: 'Accept and sign' }).click();
  await expect(page.getByText(/Accepted on .+ by Pat Example/)).toBeVisible();
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});

test('customer declines, and an old link cannot be signed', async ({ page }) => {
  await page.goto('/estimate/?demo=1&t=DEMODECLINE');
  await page.locator('#why').fill('Too expensive');
  await page.getByRole('button', { name: 'Decline' }).click();
  await expect(page.getByText('Declined: Too expensive')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);

  await page.goto('/estimate/?demo=1&t=DEMOOLD');
  await expect(page.getByText('older version')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);
});

test('the contractor can copy a customer link without sending email', async ({ page }) => {
  await page.goto('/contractor/?demo=1&role=salesman');
  await signIn(page);
  await page.getByRole('button', { name: 'Estimates' }).click();
  await page.getByRole('button', { name: /EST-0002/ }).click();
  await page.getByRole('button', { name: 'Copy customer link' }).click();
  await expect(page.getByText('Subbit does not email it.')).toBeVisible();
  await expect(page.locator('#estlink')).toHaveValue(/\/estimate\/\?t=[0-9a-f]{64}&demo=1/);
  await expect(page.getByRole('button', { name: 'Revoke customer link' })).toBeVisible();
});
