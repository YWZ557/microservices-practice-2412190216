package com.zjgsu.zyw.inertceptor;

import com.zjgsu.zyw.context.BaseContext;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import lombok.extern.slf4j.Slf4j;
import org.jspecify.annotations.Nullable;
import org.springframework.stereotype.Component;
import org.springframework.web.method.HandlerMethod;
import org.springframework.web.servlet.HandlerInterceptor;

/**
 * 鉴权已在网关注入 user-info 头，这里只负责把读者 ID 放进 BaseContext。
 */
@Slf4j
@Component
public class JwtTokenReaderInterceptor implements HandlerInterceptor {

    @Override
    public boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler) {
        if (!(handler instanceof HandlerMethod)) {
            return true;
        }
        String userInfo = request.getHeader("user-info");
        if (userInfo != null && !userInfo.isBlank()) {
            BaseContext.setCurrentId(Integer.valueOf(userInfo));
        }
        return true;
    }

    @Override
    public void afterCompletion(HttpServletRequest request, HttpServletResponse response, Object handler,
                                @Nullable Exception ex) {
        BaseContext.remove();
    }
}
