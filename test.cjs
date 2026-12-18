// Run the menu logic against a minimal DOM substitute.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const buttons = [];
const size = {}, color = {}, preview = {style: {}};
const panel = {querySelectorAll: () => [size, color], querySelector: () => preview};
const document = {
  createElement: () => ({setAttribute() {}}),
  querySelectorAll: () => buttons,
  querySelector: selector => selector === 'section' ? panel : {append: b => buttons.push(b)}
};
const html = fs.readFileSync(__dirname + '/menu.html', 'utf8');
vm.runInNewContext(html.split('<script>')[1].split('</script>')[0], {document});
assert.equal(buttons.length, 4);
const expected = [['PREMIUM','TOP','BOOST','VIP'], ['PREMIUM','TOP'], ['PREMIUM','BOOST']];
expected.forEach((tiers, i) => {
  buttons[i].onclick();
  const labels = [...panel.innerHTML.matchAll(/<b>([A-Z]+)<\/b>/g)].map(m => m[1]);
  assert.deepEqual(labels, tiers);
});
buttons[3].onclick();
size.value = 12;
color.value = '#abcd12';
color.oninput();
assert.equal(preview.style.boxShadow.split(',').length, 48);
assert.ok(preview.style.boxShadow.includes(color.value));
console.log('Menu checks passed');
