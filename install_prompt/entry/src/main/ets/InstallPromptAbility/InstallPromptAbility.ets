/*
 * Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
 * SPDX-License-Identifier: Apache-2.0
 */

import ServiceExtensionAbility from '@ohos.app.ability.ServiceExtensionAbility';
import Want from '@ohos.app.ability.Want';
import display from '@ohos.display';
import rpc from '@ohos.rpc';
import window from '@ohos.window';
import { PromptRequest, PromptSession } from '../common/PromptSession';

const TAG = 'InstallPrompt';

// Started by the bundle manager when an install fails signature verification
// and persist.bms.unverified_hap.policy is "prompt". Shows the request in a
// float window and reports the user's answer through want.parameters.callback.
export default class InstallPromptAbility extends ServiceExtensionAbility {
  onCreate(want: Want): void {
    console.info(`${TAG}: onCreate`);
  }

  onRequest(want: Want, startId: number): void {
    const callback = this.getCallback(want);
    if (callback === undefined) {
      console.error(`${TAG}: no callback in want`);
      if (PromptSession.getCurrent() === undefined) {
        this.context.terminateSelf();
      }
      return;
    }
    // A newer request replaces an unanswered one, which counts as denied.
    PromptSession.getCurrent()?.answer(false);
    const session = new PromptSession(this.getRequest(want), callback, this.context);
    PromptSession.setCurrent(session);
    this.showWindow(session, startId);
  }

  onDestroy(): void {
    console.info(`${TAG}: onDestroy`);
  }

  private getCallback(want: Want): rpc.IRemoteObject | undefined {
    const param: Object | undefined = want.parameters?.['callback'];
    if (param === undefined || param === null) {
      return undefined;
    }
    // remote objects in want parameters arrive wrapped as { type, value }
    const wrapped = param as Record<string, Object>;
    const value: Object | undefined = wrapped['value'];
    return (value !== undefined ? value : param) as rpc.IRemoteObject;
  }

  private getRequest(want: Want): PromptRequest {
    const params: Record<string, Object> = want.parameters ?? {};
    const request = new PromptRequest();
    request.bundleName = this.getString(params, 'bundleName');
    request.versionName = this.getString(params, 'versionName');
    request.label = this.getString(params, 'label');
    request.compileSdkType = this.getString(params, 'compileSdkType');
    request.reason = this.getString(params, 'reason');
    const timeout = Number(params['timeoutSeconds']);
    if (!isNaN(timeout) && timeout > 0) {
      request.timeoutSeconds = timeout;
    }
    return request;
  }

  private getString(params: Record<string, Object>, key: string): string {
    const value: Object | undefined = params[key];
    return value === undefined || value === null ? '' : String(value);
  }

  private async showWindow(session: PromptSession, startId: number): Promise<void> {
    try {
      const dis = display.getDefaultDisplaySync();
      const win = await window.createWindow({
        ctx: this.context,
        name: `InstallPrompt${startId}`,
        windowType: window.WindowType.TYPE_FLOAT
      });
      session.setWindow(win);
      await win.moveWindowTo(0, 0);
      await win.resize(dis.width, dis.height);
      // the page is a separate bundle: hand the session over through storage
      const storage: LocalStorage = new LocalStorage({ 'session': session } as Record<string, Object>);
      await win.loadContent('pages/InstallPrompt', storage);
      win.setWindowBackgroundColor('#00000000');
      await win.showWindow();
      console.info(`${TAG}: shown for ${session.request.bundleName}`);
    } catch (err) {
      // nothing on screen: deny rather than leave the installer waiting
      console.error(`${TAG}: window failed: ${JSON.stringify(err)}`);
      session.answer(false);
    }
  }
}
