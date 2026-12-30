// Slides.
//   anim.add effect      gives the selected shape an entrance on a click:
//                        "appear" or "fade"
//   anim.clear           takes the slide's entrances away
//   anim.list            -> one line per entrance on the slide, in order
#include "uno.h"

#include <com/sun/star/animations/AnimationFill.hpp>
#include <com/sun/star/animations/Timing.hpp>
#include <com/sun/star/animations/TransitionSubType.hpp>
#include <com/sun/star/animations/TransitionType.hpp>
#include <com/sun/star/animations/XAnimateSet.hpp>
#include <com/sun/star/animations/XAnimationNodeSupplier.hpp>
#include <com/sun/star/animations/XTimeContainer.hpp>
#include <com/sun/star/animations/XTransitionFilter.hpp>
#include <com/sun/star/drawing/XDrawView.hpp>
#include <com/sun/star/drawing/XShape.hpp>
#include <com/sun/star/drawing/XShapes.hpp>
#include <com/sun/star/lang/XMultiComponentFactory.hpp>
#include <com/sun/star/presentation/EffectNodeType.hpp>
#include <com/sun/star/presentation/EffectPresetClass.hpp>
#include <com/sun/star/view/XSelectionSupplier.hpp>

namespace foundry {
namespace {

namespace anim = css::animations;

template <class T>
Reference<T> node(Call& c, const char* service) {
  return Reference<T>(c.context->getServiceManager()->createInstanceWithContext(u(service), c.context), UNO_QUERY_THROW);
}

Sequence<css::beans::NamedValue> data(sal_Int16 nodeType, const char* preset) {
  std::vector<css::beans::NamedValue> v{{u("node-type"), Any(nodeType)}};
  if (preset) {
    v.push_back({u("preset-class"), Any(css::presentation::EffectPresetClass::ENTRANCE)});
    v.push_back({u("preset-id"), Any(u(preset))});
  }
  return Sequence<css::beans::NamedValue>(v.data(), v.size());
}

Any dataOf(const Reference<anim::XAnimationNode>& n, const char* name) {
  for (const css::beans::NamedValue& v : n->getUserData())
    if (v.Name == u(name)) return v.Value;
  return {};
}

std::vector<Reference<anim::XAnimationNode>> children(const Reference<anim::XAnimationNode>& n) {
  std::vector<Reference<anim::XAnimationNode>> out;
  Reference<css::container::XEnumerationAccess> list(n, UNO_QUERY);
  if (!list.is()) return out;
  Reference<css::container::XEnumeration> e = list->createEnumeration();
  while (e->hasMoreElements()) out.emplace_back(e->nextElement(), UNO_QUERY);
  return out;
}

Reference<anim::XAnimationNode> currentRoot(Call& c) {
  Reference<css::drawing::XDrawView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
  Reference<anim::XAnimationNodeSupplier> page(view->getCurrentPage(), UNO_QUERY_THROW);
  return page->getAnimationNode();
}

Reference<anim::XAnimationNode> mainSequence(const Reference<anim::XAnimationNode>& root) {
  for (const auto& n : children(root)) {
    sal_Int16 type = 0;
    if ((dataOf(n, "node-type") >>= type) && type == css::presentation::EffectNodeType::MAIN_SEQUENCE) return n;
  }
  return {};
}

/// Puts [child] into [parent] or takes it out, as far as it is not already so.
void attach(const Reference<anim::XAnimationNode>& parent, const Reference<anim::XAnimationNode>& child, bool in) {
  bool there = false;
  for (const auto& n : children(parent)) there |= n == child;
  Reference<anim::XTimeContainer> list(parent, UNO_QUERY_THROW);
  if (in && !there) list->appendChild(child);
  if (!in && there) list->removeChild(child);
}

void add(Call& c) {
  const bool fade = c.arg(0) == "fade";
  Reference<css::view::XSelectionSupplier> sel(c.doc->getCurrentController(), UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> picked(sel->getSelection(), UNO_QUERY);
  if (!picked.is() || picked->getCount() < 1) fail("click a shape or a box first");
  Reference<css::drawing::XShape> shape = at<css::drawing::XShape>(picked, 0);
  Reference<anim::XAnimationNode> root = currentRoot(c);
  Reference<anim::XAnimationNode> seq = mainSequence(root);
  if (!seq.is()) {
    seq = node<anim::XAnimationNode>(c, "com.sun.star.animations.SequenceTimeContainer");
    seq->setUserData(data(css::presentation::EffectNodeType::MAIN_SEQUENCE, nullptr));
    Reference<anim::XTimeContainer>(root, UNO_QUERY_THROW)->appendChild(seq);
  }
  auto par = [&c] { return node<anim::XAnimationNode>(c, "com.sun.star.animations.ParallelTimeContainer"); };
  auto append = [](const Reference<anim::XAnimationNode>& to, const Reference<css::uno::XInterface>& child) {
    Reference<anim::XTimeContainer>(to, UNO_QUERY_THROW)->appendChild(Reference<anim::XAnimationNode>(child, UNO_QUERY_THROW));
  };
  Reference<anim::XAnimationNode> click = par(), group = par(), effect = par();
  click->setBegin(Any(anim::Timing_INDEFINITE));
  append(seq, click);
  group->setBegin(Any(0.0));
  append(click, group);
  effect->setBegin(Any(0.0));
  effect->setFill(anim::AnimationFill::HOLD);
  effect->setUserData(data(css::presentation::EffectNodeType::ON_CLICK, fade ? "ooo-entrance-fade-in" : "ooo-entrance-appear"));
  append(group, effect);
  auto show = node<anim::XAnimateSet>(c, "com.sun.star.animations.AnimateSet");
  show->setTarget(Any(shape));
  show->setAttributeName(u("Visibility"));
  show->setTo(Any(true));
  show->setBegin(Any(0.0));
  show->setDuration(Any(0.001));
  show->setFill(anim::AnimationFill::HOLD);
  append(effect, show);
  if (fade) {
    auto filter = node<anim::XTransitionFilter>(c, "com.sun.star.animations.TransitionFilter");
    filter->setTarget(Any(shape));
    filter->setDuration(Any(0.5));
    filter->setTransition(anim::TransitionType::FADE);
    filter->setSubtype(anim::TransitionSubType::CROSSFADE);
    filter->setMode(true);
    append(effect, filter);
  }
  remember(
      c, "Animation", [seq, click] { attach(seq, click, false); }, [seq, click] { attach(seq, click, true); });
}

void clear(Call& c) {
  Reference<anim::XAnimationNode> root = currentRoot(c);
  Reference<anim::XAnimationNode> seq = mainSequence(root);
  if (!seq.is()) return;
  attach(root, seq, false);
  remember(c, "Remove animations", [root, seq] { attach(root, seq, true); }, [root, seq] { attach(root, seq, false); });
}

void list(Call& c) {
  Reference<anim::XAnimationNode> seq = mainSequence(currentRoot(c));
  if (!seq.is()) return;
  for (const auto& click : children(seq))
    for (const auto& group : children(click))
      for (const auto& effect : children(group)) {
        OUString preset;
        dataOf(effect, "preset-id") >>= preset;
        c.out.push_back(s(preset));
      }
}

}  // namespace

bool slideStep(const std::string& name, Call& c) {
  if (name == "anim.add")
    add(c);
  else if (name == "anim.clear")
    clear(c);
  else if (name == "anim.list")
    list(c);
  else
    return false;
  return true;
}

}  // namespace foundry
