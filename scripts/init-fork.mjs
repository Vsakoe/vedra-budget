import { readFile } from 'node:fs/promises';

const {
  GH_TOKEN: token,
  GITHUB_API_URL: api,
  GITHUB_EVENT_PATH: eventPath,
  GITHUB_REPOSITORY: repo,
  GITHUB_REF_NAME: sourceBranch,
  GITHUB_SHA: sourceCommit,
} = process.env;

if (!token || !api || !eventPath || !repo || !sourceCommit) {
  throw new Error('Настройка запускается из GitHub Actions.');
}
const { repository } = JSON.parse(await readFile(eventPath, 'utf8'));
if (!repository?.fork || repository.full_name.toLowerCase() !== repo.toLowerCase()) {
  throw new Error('Откройте Actions в своём форке виджета.');
}
if (sourceBranch !== repository.default_branch) {
  throw new Error(`В окне Run workflow выберите основную ветку ${repository.default_branch}.`);
}

const branch = 'budget-data';
const branchPath = `git/ref/heads/${branch}`;
const filePath = 'contents/budget.json';
const readPath = `${filePath}?ref=${branch}`;
const headers = {
  Accept: 'application/vnd.github+json',
  Authorization: `Bearer ${token}`,
  'Content-Type': 'application/json',
};

async function request(path, method = 'GET', body) {
  return fetch(`${api}/repos/${repo}/${path}`, {
    method,
    headers,
    body: body && JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  });
}

function requireSuccess(response, message) {
  if (!response.ok) throw new Error(`${message} (GitHub HTTP ${response.status}).`);
}

async function confirmOwnBudget(response) {
  requireSuccess(response, 'Не удалось прочитать бюджет');
  const file = await response.json();
  const state = JSON.parse(Buffer.from(file.content, 'base64').toString('utf8'));
  if (state.repository?.toLowerCase() !== repo.toLowerCase()) {
    throw new Error('Ветка budget-data уже содержит бюджет без метки этого форка. Проверьте происхождение файла в разделе Code.');
  }
  console.log('Форк использует ранее созданный бюджет.');
}

const existingBranch = await request(branchPath);
if (existingBranch.status === 404) {
  const created = await request('git/refs', 'POST', {
    ref: `refs/heads/${branch}`,
    sha: sourceCommit,
  });
  if (created.status === 422) {
    requireSuccess(await request(branchPath), 'Не удалось создать ветку бюджета');
  } else {
    requireSuccess(created, 'Не удалось создать ветку бюджета');
  }
} else {
  requireSuccess(existingBranch, 'Не удалось проверить ветку бюджета');
}

const existingBudget = await request(readPath);
if (existingBudget.status === 404) {
  const state = { amount: null, revision: 0, appliedRuns: [], repository: repo };
  const created = await request(filePath, 'PUT', {
    branch,
    message: 'Initialize independent widget budget',
    content: Buffer.from(`${JSON.stringify(state)}\n`).toString('base64'),
  });
  if (created.status === 409 || created.status === 422) {
    await confirmOwnBudget(await request(readPath));
  } else {
    requireSuccess(created, 'Не удалось сохранить начальный бюджет');
    console.log('Создан отдельный бюджет форка.');
  }
} else {
  await confirmOwnBudget(existingBudget);
}
