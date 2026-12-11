const { test, expect } = require('@playwright/test');

async function signIn(page) {
  await page.locator('form[data-form=signin] button.btn').click();
  await expect(page.locator('header h1')).toHaveText('Jobs');
}

test('owner pipeline totals, stale quotes, send to production, and the sales schedule', async ({ page }) => {
  await page.goto('/contractor/?demo=1');
  await signIn(page);
  const card = page.locator('.pipe-card');
  await expect(card).toContainText('5 open · $40,200');
  await expect(card).toContainText('Won this month $14,300 · 67% win rate');
  await expect(card).toContainText('New Lead');
  await expect(card).toContainText('Estimate Sent');
  await expect(card).toContainText('Ready to Schedule');
  await card.screenshot({ path: '/tmp/pipeline-card.png' });

  await card.click();
  await expect(page.locator('header h1')).toHaveText('Pipeline');
  await expect(page.getByText('Estimate for the addition')).toBeVisible();
  await expect(page.getByText('Stale').first()).toBeVisible();
  await expect(page.getByText('Call back on the porch')).toBeVisible();
  await expect(page.getByText('Overdue').first()).toBeVisible();
  await page.screenshot({ path: '/tmp/pipeline-view.png', fullPage: true });

  await page.getByRole('button', { name: /Won gutter package/ }).click();
  await expect(page.getByRole('button', { name: 'Send to production' })).toBeVisible();
  await page.getByRole('button', { name: 'Send to production' }).click();
  await page.getByRole('button', { name: 'Yes, send to production' }).click();
  await expect(page.getByText('Sent to production. It is Ready to Schedule.')).toBeVisible();
  await expect(page.getByText('Ready to schedule').first()).toBeVisible();

  await page.getByRole('button', { name: 'Schedule' }).click();
  await expect(page.getByRole('button', { name: 'Sales Schedule' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Install Schedule' })).toBeVisible();
  await page.getByRole('button', { name: 'Sales Schedule' }).click();
  await expect(page.getByRole('heading', { name: 'Backlog' })).toBeVisible();
  await expect(page.getByText('Call about color')).toBeVisible();
  await expect(page.getByText('Measure the front')).toBeVisible();
  await expect(page.getByRole('button', { name: 'All reps' })).toBeVisible();
  await expect(page.locator('[data-act=apptrep][data-id=demo-sales]')).toHaveText('Sam Seller');
  await expect(page.getByRole('button', { name: 'Appointment types' })).toBeVisible();
  await page.screenshot({ path: '/tmp/sales-schedule.png', fullPage: true });

  await page.getByRole('button', { name: 'Appointment types' }).click();
  await expect(page.locator('header h1')).toHaveText('Appointment types');
  await expect(page.locator('[data-name=ty-sales]')).toHaveValue('Sales Appt');
  await page.getByRole('button', { name: 'Back' }).click();

  const add = page.locator('.sales-col').first().getByRole('button', { name: '+ Add' });
  await add.click();
  await expect(page.locator('#apprep')).toBeVisible();
  await expect(page.locator('#apptype option')).toHaveCount(4);
});

test('salesman sees only their pipeline and their own calendar', async ({ page }) => {
  await page.goto('/contractor/?demo=1&role=salesman');
  await signIn(page);
  const card = page.locator('.pipe-card');
  await expect(card).toContainText('1 open · $7,600');
  await expect(card).toContainText('no decisions yet');
  await expect(page.getByText('Siding and gutters')).toHaveCount(0);
  await expect(page.getByText('Won gutter package')).toHaveCount(0);
  await card.click();
  await expect(page.getByText('Sam estimate, soffit color')).toBeVisible();
  await expect(page.getByText('Won gutter package')).toHaveCount(0);
  await expect(page.getByText('Estimate for the addition')).toHaveCount(0);

  await page.getByRole('button', { name: 'Schedule' }).click();
  await page.getByRole('button', { name: 'Sales Schedule' }).click();
  await expect(page.getByText('Roof inspection')).toBeVisible();
  await page.getByRole('button', { name: /Meet at Sample St/ }).click();
  await expect(page.getByText('555-0121')).toBeVisible();
  await expect(page.getByText('123 Sample St, Anytown, WI')).toBeVisible();
  await expect(page.getByText('Siding and gutters')).toBeVisible();
  await expect(page.locator('#appcu')).toHaveCount(0);
  await page.locator('#appnotes').fill('On my way');
  await page.getByRole('button', { name: 'Save appointment' }).click();
  await expect(page.locator('header h1')).toHaveText('Schedule');
  await page.getByRole('button', { name: /Meet at Sample St/ }).click();
  await expect(page.locator('#appnotes')).toHaveValue('On my way');
  await page.getByRole('button', { name: 'Back' }).click();
  await page.getByRole('button', { name: 'Jobs', exact: true }).click();
  await expect(page.getByText('Siding and gutters')).toHaveCount(0);
  await expect(page.locator('.pipe-card')).not.toContainText('Siding and gutters');
  await page.getByRole('button', { name: 'Schedule', exact: true }).click();
  await page.getByRole('button', { name: 'Sales Schedule' }).click();
  await expect(page.getByText('Design the porch')).toHaveCount(0);
  await expect(page.getByText('Call about color')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'All reps' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Appointment types' })).toHaveCount(0);
  await page.locator('.sales-col').nth(1).getByRole('button', { name: '+ Add' }).click();
  await expect(page.locator('#apprep')).toHaveCount(0);
  await expect(page.locator('#apptitle')).toBeVisible();
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});
