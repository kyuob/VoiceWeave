import LyricSplice
import SwiftUI

struct RecoveryMenu: View {
  @Bindable var vm: Studio
  var body: some View {
    if !vm.backups.isEmpty {
      Menu {
        ForEach(vm.backups) { item in
          Button(item.date.formatted(date: .abbreviated, time: .standard)) { vm.restore(item) }
        }
      } label: {
        Label("복구 " + String(vm.backups.count), systemImage: "clock.arrow.circlepath")
      }
      .frame(width: 94).accessibilityLabel("자동 복구본 열기")
    }
  }
}

struct MeasurePanel: View {
  @Bindable var vm: Studio
  func row(_ name: String, _ l: Level) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(name).font(.headline)
      Text(l.integratedLUFS.map { String(format: "%.2f LUFS", $0) } ?? "음량 측정 불가")
        .font(.system(size: 19, weight: .medium, design: .monospaced)).foregroundStyle(mint)
      Text(l.peakDB <= -199 ? "무음" : String(format: "피크 %.2f dBTP", l.peakDB))
        .foregroundStyle(l.peakDB > -1 ? Color.orange : muted)
    }.accessibilityElement(children: .combine)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      Text("출력 음량").font(.headline)
      Text("선택 중심 10초를 같은 믹스로 비교합니다. 전체 측정에는 적용한 보정만 포함됩니다.").font(.callout).foregroundStyle(muted)
      HStack {
        Button("구간 측정") { vm.measure(false) }.buttonStyle(ActionStyle(primary: true))
        Button("전체 측정") { vm.measure(true) }.buttonStyle(ActionStyle())
      }
      if let result = vm.context {
        Text(
          clockText(result.range.lowerBound, vm.rate) + " – "
            + clockText(result.range.upperBound, vm.rate)
        ).font(.caption.monospacedDigit())
        row(result.b == nil ? "적용본" : (vm.focusComparison ? "A · 자음 강조" : "A · 적용본"), result.a)
        if let b = result.b {
          row(vm.focusComparison && vm.method == .borrow ? "B · 자음 이식" : "B · 수정안", b)
        }
        if let d = result.difference {
          Text(abs(d) < 0.01 ? "음량 차이 0.01 LU 미만" : String(format: "B − A   %+.2f LU", d))
            .fontWeight(.medium)
          if abs(d) > 0.3 { Text("음량 차이가 있어요. 큰 쪽이 더 선명하게 느껴질 수 있습니다.").foregroundStyle(.orange) }
        }
        if result.a.integratedLUFS == nil { Text("무음이거나 구간이 너무 짧습니다.").foregroundStyle(muted) }
      }
      if vm.session?.backing != nil {
        Divider()
        Text("원곡과 스템 비교").font(.headline)
        Text("시작 위치와 길이가 같은 원곡 WAV를 고르세요. 원곡은 프로젝트에 저장되지 않습니다.").font(.callout).foregroundStyle(
          muted)
        Button("원곡 선택") { vm.chooseMaster() }.buttonStyle(ActionStyle())
        if let x = vm.residual {
          row("원곡", x.original)
          row("무보정 합산본", x.sum)
          Text(x.identical ? "샘플이 모두 같습니다." : String(format: "잔차 %.2f dBFS RMS", x.residual.rmsDB))
          Text(x.identical ? "" : "마스터링이나 시작점 차이도 잔차에 포함됩니다.").foregroundStyle(muted)
          if x.sumWouldClip { Text("합산본의 출력 여유가 부족합니다.").foregroundStyle(.orange) }
          HStack {
            Button("원곡") { vm.compareReference(false) }.buttonStyle(
              ActionStyle(active: vm.originalComparison && !vm.currentB))
            Button("합산본") { vm.compareReference(true) }.buttonStyle(
              ActionStyle(active: vm.originalComparison && vm.currentB))
          }
          if vm.originalComparison { Button("편집 듣기로 복귀") { vm.invalidate() } }
        }
      }
    }
  }
}

struct WordsPanel: View {
  @Bindable var vm: Studio
  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      Text("발음과 가사").font(.headline)
      Text("0.4~15초의 한 소절을 가사 한 줄에 연결하세요. 기기 내 대조와 Astra 분석 중 선택할 수 있어요.").foregroundStyle(muted)
      Button("분석 방법과 준비 사항") { vm.setup = .start }.buttonStyle(.link)
      if vm.pendingRows.count > 1 {
        Button("기기에서 \(vm.pendingRows.count)줄 대조") { vm.reviewLines() }.buttonStyle(ActionStyle())
      }
      if let line = vm.selectedLine {
        if LyricCheck.tokens(line.text).isEmpty {
          Text("왼쪽 가사 칸에 이 구간의 가사를 입력하세요.").foregroundStyle(mint)
        } else {
          Text(line.text).font(.title3.weight(.medium)).foregroundStyle(mint)
          if let a = line.start, let b = line.end {
            Text(clockText(a, vm.rate) + " – " + clockText(b, vm.rate)).font(
              .caption.monospacedDigit())
            let valid = b - a >= vm.rate * 2 / 5 && b - a <= vm.rate * 15
            if valid {
              CausePanel(vm: vm, line: line).id(line.id)
              Divider()
              Text("기기 내 받아쓰기").font(.subheadline.weight(.medium))
              Button(
                vm.work.reviewOnly
                  ? "완성곡 받아쓰기" : (vm.session?.backing == nil ? "보컬 받아쓰기" : "합산본 받아쓰기")
              ) {
                vm.transcribe(.mix)
              }.buttonStyle(ActionStyle())
              if vm.session?.backing != nil {
                Button("보컬만 받아쓰기") { vm.transcribe(.voice) }.buttonStyle(ActionStyle())
              }
            } else {
              Text("0.4초에서 15초 사이의 한 줄을 연결하세요.").foregroundStyle(.orange)
            }
          } else {
            Text("왼쪽에서 현재 구간에 연결해 주세요.").foregroundStyle(muted)
          }
          Divider()
          if let words = line.heard {
            Divider()
            if line.cause == nil {
              AdvicePanel(vm: vm, row: line).id(line.id)
            } else {
              Text("별도 대조 기록").font(.headline)
            }
            if let mix = line.mixReading {
              Text(vm.work.reviewOnly ? "완성곡" : "합산본").font(.headline)
              Text(mix).textSelection(.enabled)
            }
            if let solo = line.soloReading {
              Text("보컬").font(.headline)
              Text(solo).textSelection(.enabled)
            }
            let rows = LyricCheck.report(expected: line.text, heard: line.mixReading ?? words)
            ForEach(rows.indices, id: \.self) { i in Text(rows[i]).foregroundStyle(sky) }
            if let solo = line.soloReading, line.mixReading != nil {
              Text(
                "보컬 · "
                  + LyricCheck.report(expected: line.text, heard: solo).joined(separator: " / ")
              ).foregroundStyle(muted)
            }
            if line.mixReading != nil && line.soloReading != nil {
              HStack {
                Button("합산본 지우기") { vm.setTranscript("", source: "합산본", for: line.id) }
                Button("보컬 지우기") { vm.setTranscript("", source: "보컬", for: line.id) }
              }
            }
            Button("대조 기록 지우기") { vm.setTranscript("", source: "", for: line.id) }
          }
        }
      } else {
        Text("가사를 추가하고 왼쪽에서 확인할 줄을 선택하세요.").foregroundStyle(muted)
      }
    }
  }
}
