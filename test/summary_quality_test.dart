import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/summary_quality.dart';

void main() {
  const correction = '最终决定将上市时间调整为8月15号。\n呃，调整为5月18号。5月10号仅作为内部试销售日期。';

  test('reject only unqualified reassertion of a corrected decision', () {
    final check = SummaryQuality(correction);
    for (final line in [
      '## 一句话结论\n正式上市日期为8月15日。',
      '最终确定八月十五号正式上市。',
      '正式上市日：8月15日。\n正式上市日：5月18日。',
    ]) {
      expect(check.needsReview(line), isTrue, reason: line);
    }
    for (final line in [
      '5月18日正式上市，5月10日仅内部试销。',
      '8月15日是原计划，最终改为5月18日。',
      '「最终决定将上市时间调整为8月15号」随后更正。',
      '正式上市日为8月15日还是5月18日，尚未明确。',
      '正式上市日期为8月15日？',
      '8月15日正式上市，随后已改口。',
      '原建议8月15日正式上市。现在待确认。',
      '8月15日正式交付。',
      '18月15日正式上市。',
    ]) {
      expect(check.needsReview(line), isFalse, reason: line);
    }
    expect(
      SummaryQuality('最终确认交付日定在九月七日，不对，定在十月二日。').needsReview('正式交付时间为9月7号'),
      isTrue,
    );
    for (final uncertain in [
      '原来考虑8月15号，有人建议5月18号，但尚未决定。',
      '建议$correction',
      '$correction 另一款产品8月15日正式上市。',
      '最终确定投产日期为8月15日。发售改成5月18日。',
    ]) {
      expect(SummaryQuality(uncertain).needsReview('8月15日正式上市。'), isFalse);
    }
  });

  test('signals survive chunk boundaries and are scoped to one response', () {
    final check = SummaryQuality('安排下次会议。');
    const header = '## 录音标题\n会议日期安排\n## 一句话结论\n';
    expect(check.holdPreview('$header我再读一遍'), isFalse);
    expect(check.holdPreview('$header我再读一遍指令'), isTrue);
    expect(check.holdPreview("$header我再读一遍指令。${'其他内容。' * 40}"), isTrue);
    expect(check.needsReview('$header我再读一遍指令。'), isFalse);
    final bad = '再读指令，重新审视文本。根据用户指令，我需要分析提示词。' * 6;
    expect(check.needsReview(header + bad), isTrue);
    expect(SummaryQuality(bad).needsReview(header + bad), isFalse);
    final english = SummaryQuality('We will ship in May.');
    expect(
      english.needsReview('Reread the prompt. Re-examine the transcript. ' * 4),
      isTrue,
    );
    expect(english.needsReview('The product will ship in May.'), isFalse);
  });

  test('length, ambiguity, and a real A/B discussion alone never quarantine', () {
    final check = SummaryQuality('方案A和方案B均可，先做小范围试点。');
    for (final answer in [
      '方案A先试点，方案B推迟。最终排期待确认。',
      '记录员要重新审视文本，核实报价。',
      '待确认。',
      'No decision yet. ' * 170,
      '## 录音标题\n仓库改造\n## 一句话结论\n方案A先试点。\n## 待办任务\n无\n## 待定事项\n无',
      '## Objectives\nRe-examine the transcript and discuss alternatives A and B.',
    ]) {
      expect(check.needsReview(answer), isFalse);
    }
  });

  test(
    'empty scaffolds and dominant loops are distinct from optional empty fields',
    () {
      final check = SummaryQuality('讨论销售初期的配送方式。');
      expect(
        check.needsReview('## 录音标题\n配送安排\n## 一句话结论\n暂无\n## 待定事项\n无待定事项'),
        isTrue,
      );
      expect(
        check.needsReview(
          '## Recording title\nDraft\n## Takeaway\nNone\n## Tasks\nN/A',
        ),
        isTrue,
      );
      const block = '- 线下渠道先按门店确认的订单发货，线上渠道按原有流程安排，暂不接受新的预订。';
      expect(check.needsReview('$block\n' * 16), isTrue);
      expect(check.needsReview('$block\n' * 2), isFalse);
    },
  );
}
