const { test, expect } = require('@playwright/test');

async function signIn(page) {
  await page.locator('form[data-form=signin] button.btn').click();
  await expect(page.locator('header h1')).toHaveText('Jobs');
}

test('owner prints an estimate and a salesman only sees their own', async ({ page }) => {
  await page.goto('/contractor/?demo=1');
  await signIn(page);
  await page.getByRole('button', { name: 'Estimates' }).click();
  await expect(page.getByRole('heading', { name: 'Estimates' })).toBeVisible();
  await expect(page.getByText('EST-0001')).toBeVisible();
  await expect(page.getByText('EST-0002')).toBeVisible();
  await page.getByRole('button', { name: 'Sent', exact: true }).click();
  await expect(page.getByText('EST-0001')).toHaveCount(0);
  await page.getByRole('button', { name: /EST-0002/ }).click();
  await expect(page.getByText('Print or save as PDF')).toBeVisible();
  await expect(page.getByText('Demo General Contracting').first()).toBeVisible();
  await expect(page.getByText('$1,840').first()).toBeVisible();
  const colors = await page.locator('.est-doc').evaluate(el => {
    const head = el.querySelector('.est-head');
    const bar = el.querySelector('.est-bar');
    const grand = el.querySelector('.grand');
    const cs = n => getComputedStyle(n);
    return {
      headBg: cs(head).backgroundColor,
      headColor: cs(head).color,
      bar: cs(bar).backgroundColor,
      grandBg: cs(grand).backgroundColor,
      grandColor: cs(grand).color,
      text: el.innerText
    };
  });
  expect(colors.headBg).toBe('rgb(22, 35, 59)');
  expect(colors.headColor).toBe('rgb(255, 255, 255)');
  expect(colors.bar).toBe('rgb(242, 169, 59)');
  expect(colors.grandBg).toBe('rgb(242, 169, 59)');
  expect(colors.grandColor).toBe('rgb(22, 35, 59)');
  expect(colors.text).not.toMatch(/pay_amount|\$880|\$3,600|green/i);
  const stacked = await page.locator('.est-doc table.lines thead').evaluate(el => getComputedStyle(el).display);
  expect(stacked).toBe('none');
  await expect(page.getByText('Vented soffit')).toBeVisible();
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});

test('a job already in production is not pulled back to Won', async ({ page }) => {
  await page.goto('/contractor/?demo=1&role=salesman');
  await signIn(page);
  await page.getByRole('button', { name: 'Estimates' }).click();
  await page.getByRole('button', { name: /EST-0003/ }).click();
  await expect(page.getByRole('button', { name: 'Accept' })).toHaveCount(0);
  await expect(page.getByText('already past the sales stages')).toBeVisible();
  await expect(page.getByText('marks the job Won')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Yes, record it' })).toHaveCount(0);
  await page.getByRole('button', { name: 'Jobs' }).click();
  await page.getByRole('button', { name: /Already in production/ }).click();
  await expect(page.getByText('In progress', { exact: true })).toBeVisible();
  await expect(page.getByText('$500', { exact: true })).toBeVisible();
});

test('owner can record an estimate on a past-sales job without moving it', async ({ page }) => {
  await page.goto('/contractor/?demo=1');
  await signIn(page);
  await page.getByRole('button', { name: 'Estimates' }).click();
  await page.getByRole('button', { name: /EST-0003/ }).click();
  await expect(page.getByRole('button', { name: 'Accept' })).toBeVisible();
  await expect(page.getByText('marks the job Won')).toBeVisible();
  await page.getByRole('button', { name: 'Accept' }).click();
  await expect(page.getByText('Record it as accepted?')).toBeVisible();
  await page.getByRole('button', { name: 'Yes, record it' }).click();
  await expect(page.getByText('The job stage and price were left as they are.')).toBeVisible();
  await page.getByRole('button', { name: 'Jobs' }).click();
  await page.getByRole('button', { name: /Already in production/ }).click();
  await expect(page.locator('.pill').filter({ hasText: /^In progress$/ })).toBeVisible();
  await expect(page.locator('.card', { hasText: 'Contract' }).getByText('$500', { exact: true })).toBeVisible();
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});

test('salesman accepts only their estimate and replaces the contract price after asking', async ({ page }) => {
  await page.goto('/contractor/?demo=1&role=salesman');
  await signIn(page);
  await page.getByRole('button', { name: 'Estimates' }).click();
  await expect(page.getByText('EST-0002')).toBeVisible();
  await expect(page.getByText('EST-0001')).toHaveCount(0);
  await expect(page.getByText('Sample Homeowner')).toHaveCount(0);
  await page.getByRole('button', { name: /EST-0002/ }).click();
  await expect(page.getByRole('button', { name: 'Delete' })).toHaveCount(0);
  await expect(page.getByText('Marking an estimate sent does not email it.')).toBeVisible();
  await page.getByRole('button', { name: 'Accept' }).click();
  await expect(page.getByText('Replace the contract price?')).toBeVisible();
  await expect(page.getByText('$2,400')).toBeVisible();
  await page.getByRole('button', { name: 'Yes, replace it' }).click();
  await expect(page.getByText('The job is Won')).toBeVisible();
  await page.getByRole('button', { name: 'Jobs' }).click();
  await page.getByRole('button', { name: /Soffit and fascia/ }).click();
  await expect(page.getByText('$1,840', { exact: true })).toBeVisible();
  await expect(page.locator('.pill').filter({ hasText: /^Won$/ })).toBeVisible();
  await expect(page.getByText('Subcontractor pay', { exact: true })).toHaveCount(0);
});
