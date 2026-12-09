declare module "node:sqlite" {
  export class DatabaseSync {
    constructor(path: string);
    exec(sql: string): void;
    prepare(sql: string): {
      get(...args: unknown[]): unknown;
      all(...args: unknown[]): unknown[];
      run(...args: unknown[]): { changes: number | bigint };
    };
  }
}
declare module "node:fs" {
  export function readFileSync(path: URL | string, encoding: string): string;
}
