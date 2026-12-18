'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { MAIN_ETS } = require('./harness.cjs');

function stringResources() {
  const file = path.resolve(__dirname, '../../main/resources/base/element/string.json');
  const data = JSON.parse(fs.readFileSync(file, 'utf8'));
  const map = new Map();
  for (const item of data.string) {
    map.set(item.name, item.value);
  }
  return map;
}

const tests = [
  ['今日页空状态：已有课表但当天无课显示今天没有课程而非没有课表', () => {
    const page = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/today/TodayPage.ets'), 'utf8');
    const strings = stringResources();

    assert.equal(strings.get('today_no_course_title'), '今天没有课程');
    assert.equal(strings.get('today_no_course_desc'),
      '今天没有安排课程，可以查看其它日期或稍后刷新。');
    assert.equal(strings.get('today_next_done'), '今天没有更多课程。');
    assert.equal(strings.get('today_empty_title'), '还没有课表',
      '未抓取到任何课表课程时才显示还没有课表');
    assert.ok(strings.get('today_empty_desc').includes('完成教务同步或手动添加课程'));

    assert.ok(page.includes('@State hasSemesterCourses: boolean = false;'));
    const loadStart = page.indexOf('private async load(): Promise<void>');
    assert.ok(loadStart >= 0);
    const listCoursesAt = page.indexOf('await TimetableRepository.listCourses', loadStart);
    const weekCheckAt = page.indexOf('if (this.todayWeek < 1', listCoursesAt);
    const coursesOnDateAt = page.indexOf('this.courses = coursesOnDate(', loadStart);
    assert.ok(listCoursesAt > loadStart && weekCheckAt > listCoursesAt,
      '读取学期课程以判断是否有课表，再进行当天周次与无课分支');
    assert.ok(coursesOnDateAt > weekCheckAt, '当天课程按日期筛选，周末可为空');
    assert.ok(page.includes('this.hasSemesterCourses = semesterCourses.length > 0;'));
    assert.equal((page.match(/this\.hasSemesterCourses = false;/g) || []).length >= 2, true,
      '无学期及加载异常时必须清空已有课表标记');

    const noCourseAt = page.indexOf('} else if (this.hasSemesterCourses) {');
    assert.ok(noCourseAt >= 0, '当天无课且学期已有课程时需要独立空状态');
    const noCourseEnd = page.indexOf('} else {', noCourseAt);
    assert.ok(noCourseEnd > noCourseAt);
    const noCourseBlock = page.slice(noCourseAt, noCourseEnd);
    assert.ok(noCourseBlock.includes('today_no_course_title'));
    assert.ok(noCourseBlock.includes('today_no_course_desc'));
    assert.equal(noCourseBlock.includes('today_add_course'), false,
      '已有课表但当天无课时不应提示手动添加课表');
    assert.equal(noCourseBlock.includes('today_empty_title'), false);

    const noTimetableAt = page.indexOf('today_empty_title', noCourseAt);
    assert.ok(noTimetableAt > noCourseAt, '保留完全没有课表时的引导分支');
    const noTimetableEnd = page.indexOf('if (this.todayExams().length', noTimetableAt);
    assert.ok(noTimetableEnd > noTimetableAt);
    const noTimetableBlock = page.slice(noTimetableAt, noTimetableEnd);
    assert.ok(noTimetableBlock.includes('today_add_course'));

    assert.ok(page.includes("Text(this.hasSemesterCourses\n              ? $r('app.string.today_next_done')\n              : $r('app.string.today_next_hint'))"),
      '已有课表但今天无后续课程时使用已无更多课程提示');
  }]
];

module.exports = { tests };
