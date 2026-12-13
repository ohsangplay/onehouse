import type { Context } from 'hono';
import type { AppEnv, SpaceKind } from '../types';

/** 한지붕 가계부 웹 버전 주소 (화면 + /api) */
export const BUDGET_WEB_HOST = '1h-budget.ohsangplay.com';

export type AppInfo = { kind: SpaceKind; name: string; noun: string; scheme: string };

/** 어느 앱의 요청인지: 가계부(api…/onehouse/budget, 1h-budget 웹) / 메모(그 밖) */
export function appOf(c: Context<AppEnv>): AppInfo {
  const base = c.req.header('x-onehouse-base') ?? '';
  const host = new URL(c.req.url).hostname;
  return base.endsWith('/budget') || host === BUDGET_WEB_HOST
    ? { kind: 'budget', name: '한지붕 가계부', noun: '가계부', scheme: 'onehouse-budget' }
    : { kind: 'memo', name: '한지붕 메모', noun: '메모집', scheme: 'onehouse-memo' };
}

/** 앱·웹에서 온 요청인지 (운영 경로가 붙은 요청만. 경로 없는 로컬 시험 요청은 아니다) */
export function fromApp(c: Context<AppEnv>): boolean {
  const base = c.req.header('x-onehouse-base') ?? '';
  return base.endsWith('/budget') || base.endsWith('/memo') || base === '/api';
}
