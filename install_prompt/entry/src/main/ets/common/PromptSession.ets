/*
 * Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
 * SPDX-License-Identifier: Apache-2.0
 */

import rpc from '@ohos.rpc';
import window from '@ohos.window';
import common from '@ohos.app.ability.common';

const TAG = 'InstallPrompt';
// Must match unverified_hap_policy.cpp in bundle_framework.
const CALLBACK_DESCRIPTOR = 'OHOS.AppExecFwk.IUnverifiedHapPromptCallback';
const CODE_ON_RESULT = 1;
const DECISION_DENY = 0;
const DECISION_ALLOW = 1;

export class PromptRequest {
  bundleName: string = '';
  versionName: string = '';
  label: string = '';
  compileSdkType: string = '';
  reason: string = '';
  timeoutSeconds: number = 120;
}

// One install prompt: the request BMS sent and the way back to it.
export class PromptSession {
  private static current: PromptSession | undefined = undefined;

  request: PromptRequest;
  private callback: rpc.IRemoteObject;
  private context: common.ServiceExtensionContext;
  private win: window.Window | undefined = undefined;
  private answered: boolean = false;

  constructor(request: PromptRequest, callback: rpc.IRemoteObject, context: common.ServiceExtensionContext) {
    this.request = request;
    this.callback = callback;
    this.context = context;
  }

  static getCurrent(): PromptSession | undefined {
    return PromptSession.current;
  }

  static setCurrent(session: PromptSession | undefined): void {
    PromptSession.current = session;
  }

  setWindow(win: window.Window): void {
    this.win = win;
  }

  // Sends the answer once; later calls (a second tap, the timeout) are ignored.
  async answer(allow: boolean): Promise<void> {
    if (this.answered) {
      return;
    }
    this.answered = true;
    console.info(`${TAG}: ${this.request.bundleName} ${allow ? 'allowed' : 'denied'}`);
    const data = rpc.MessageSequence.create();
    const reply = rpc.MessageSequence.create();
    try {
      data.writeInterfaceToken(CALLBACK_DESCRIPTOR);
      data.writeInt(allow ? DECISION_ALLOW : DECISION_DENY);
      await this.callback.sendMessageRequest(CODE_ON_RESULT, data, reply, new rpc.MessageOption());
    } catch (err) {
      console.error(`${TAG}: answer failed: ${JSON.stringify(err)}`);
    } finally {
      data.reclaim();
      reply.reclaim();
    }
    await this.close();
  }

  async close(): Promise<void> {
    if (PromptSession.current === this) {
      PromptSession.current = undefined;
    }
    try {
      await this.win?.destroyWindow();
    } catch (err) {
      console.error(`${TAG}: destroyWindow failed: ${JSON.stringify(err)}`);
    }
    this.win = undefined;
    if (PromptSession.current === undefined) {
      this.context.terminateSelf();
    }
  }
}
