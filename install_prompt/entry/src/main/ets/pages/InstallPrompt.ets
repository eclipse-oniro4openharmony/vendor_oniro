/*
 * Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
 * SPDX-License-Identifier: Apache-2.0
 */

import { PromptRequest, PromptSession } from '../common/PromptSession';

const ONE_SECOND = 1000;

let storage = LocalStorage.getShared();

@Entry(storage)
@Component
struct InstallPrompt {
  private session: PromptSession | undefined = storage.get<PromptSession>('session');
  private request: PromptRequest = this.session?.request ?? new PromptRequest();
  private timer: number = -1;
  @State remaining: number = 0;

  aboutToAppear(): void {
    this.remaining = this.request.timeoutSeconds;
    this.timer = setInterval(() => {
      this.remaining--;
      if (this.remaining <= 0) {
        this.finish(false);
      }
    }, ONE_SECOND);
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private finish(allow: boolean): void {
    this.stopTimer();
    this.session?.answer(allow);
  }

  private reasonText(): Resource {
    if (this.request.reason === 'unsigned') {
      return $r('app.string.reason_unsigned');
    }
    if (this.request.reason === 'store_release_from_shell') {
      return $r('app.string.reason_store_release_from_shell');
    }
    return $r('app.string.reason_untrusted');
  }

  build() {
    Stack() {
      Column() {
        Image($r('app.media.icon'))
          .width(48)
          .height(48)
          .margin({ bottom: 12 })
        Text($r('app.string.title'))
          .fontSize(20)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .textAlign(TextAlign.Center)
        Text(this.request.label !== '' ? this.request.label : this.request.bundleName)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .margin({ top: 16 })
          .textAlign(TextAlign.Center)
        Text(this.request.bundleName)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 2 })
        if (this.request.versionName !== '') {
          Text($r('app.string.version', this.request.versionName))
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
        }
        Text(this.reasonText())
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
          .margin({ top: 16 })
          .width('100%')
        if (this.request.compileSdkType === 'HarmonyOS') {
          Text($r('app.string.harmonyos_note'))
            .fontSize(15)
            .fontColor($r('app.color.text_primary'))
            .margin({ top: 8 })
            .width('100%')
        }
        if (this.request.reason !== 'store_release_from_shell') {
          Text($r('app.string.limited_note'))
            .fontSize(15)
            .fontColor($r('app.color.text_primary'))
            .margin({ top: 8 })
            .width('100%')
        }
        Text($r('app.string.trust_note'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.warning'))
          .margin({ top: 8 })
          .width('100%')
        Text($r('app.string.closes_in', this.remaining))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 12 })
        Row() {
          Button($r('app.string.deny'))
            .id('install_prompt_deny')
            .layoutWeight(1)
            .backgroundColor($r('app.color.accent'))
            .fontColor(Color.White)
            .onClick(() => this.finish(false))
          Blank().width(12)
          Button($r('app.string.allow'))
            .id('install_prompt_allow')
            .layoutWeight(1)
            .backgroundColor(Color.Transparent)
            .fontColor($r('app.color.accent'))
            .onClick(() => this.finish(true))
        }
        .width('100%')
        .margin({ top: 20 })
      }
      .width('88%')
      .padding(24)
      .borderRadius(24)
      .backgroundColor($r('app.color.card'))
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.scrim'))
  }
}
